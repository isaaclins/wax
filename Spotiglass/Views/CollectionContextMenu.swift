import AppKit
import SwiftUI

/// A whole playlist, album or artist shown as a tile, card or row. Every place that shows one
/// builds its right-click menu from here, so a Home tile, a search card and the sidebar row of
/// the same playlist offer the same entries in the same order (#478).
enum CollectionMenuTarget: Equatable {
    case playlist(MusicPlaylistSummary)
    /// An artist, or a pinned playlist or album in the sidebar: the pin is all it knows.
    case pinnable(PinnedItem)
    /// An album card, with the artists the card already names by ID, so Go to Artist opens
    /// one at once. A pin knows none; Go to Artist looks them up then (#1068).
    case album(PinnedItem, artists: [MusicArtistRef])

    var pinnedItem: PinnedItem {
        switch self {
        case .playlist(let summary): .playlist(summary)
        case .pinnable(let item), .album(let item, _): item
        }
    }

    /// What Play, Shuffle and Add to Queue act on: a playlist or an album, never an artist,
    /// a song or Liked Songs (#1068).
    var playableCollection: PlayableCollection? {
        switch self {
        case .playlist(let summary):
            return PlayableCollection(
                kind: .playlist, id: summary.id, title: summary.name, artists: [], trackCount: summary.trackCount)
        case .album(let item, let artists):
            return PlayableCollection(pin: item, artists: artists)
        case .pinnable(let item):
            return PlayableCollection(pin: item, artists: [])
        }
    }
}

/// A playlist or an album as a whole, for the menu's Play, Shuffle, Add to Queue and (albums)
/// Go to Artist (#1068).
struct PlayableCollection: Equatable {
    enum Kind: Equatable {
        case playlist
        case album
    }

    let kind: Kind
    /// The service's own ID, as the playlist or album page is opened with.
    let id: String
    let title: String
    /// The album's artists by ID when the card knew them; empty means look them up.
    let artists: [MusicArtistRef]
    /// The playlist's size as the card or pin knows it; `nil` when it doesn't. Add to Queue reads
    /// only a long playlist's first pages, so this is what names its real size (#1095).
    let trackCount: Int?

    init(kind: Kind, id: String, title: String, artists: [MusicArtistRef], trackCount: Int? = nil) {
        self.kind = kind
        self.id = id
        self.title = title
        self.artists = artists
        self.trackCount = trackCount
    }

    /// A pinned playlist or album; `nil` for every other kind of pin.
    init?(pin: PinnedItem, artists: [MusicArtistRef]) {
        let kind: Kind
        switch pin.kind {
        case .playlist: kind = .playlist
        case .album: kind = .album
        case .artist, .track, .likedSongs: return nil
        }
        guard let id = PinnedItem.itemID(ofPinID: pin.id) else { return nil }
        self.init(
            kind: kind, id: id, title: pin.title, artists: kind == .album ? artists : [],
            trackCount: kind == .playlist ? pin.playlistTrackCount : nil)
    }

    /// What Play starts, as the page's own Play does: the URI names the service that owns the
    /// ID (an Apple Music album ID means nothing to Spotify), and `playlistID` marks the
    /// sidebar row that shows the playing badge.
    func playbackTarget(service: MusicService = MusicServiceSelection.current) -> DetailHeaderPlaybackTarget {
        let scheme = service == .appleMusic ? AppleMusicItemMapping.uriScheme : "spotify"
        let kindName = kind == .album ? "album" : "playlist"
        return .context(uri: "\(scheme):\(kindName):\(id)", playlistID: id)
    }
}

enum CollectionMenuEntry: Equatable {
    case play
    case shuffle
    case addToQueue
    case goToArtist
    case editPlaylistName
    case deletePlaylist
    case copyLink
    case pin
    case unpin
}

/// The entries of one collection's menu, in groups a divider separates.
struct CollectionMenu: Equatable {
    /// Inside the sidebar "Unpin" says enough; everywhere else it names the sidebar.
    enum Placement {
        case sidebar
        case content
    }

    let sections: [[CollectionMenuEntry]]
    /// What Copy Link copies, or why it can't (#1067); `nil` leaves Copy Link out.
    var link: MusicShareLink?

    var entries: [CollectionMenuEntry] { sections.flatMap { $0 } }

    /// `canPlay` is false where nothing can play (Apple Music without a subscription, or a menu
    /// outside the browser): the playlist or album then offers only what it did before #1068.
    static func menu(
        for target: CollectionMenuTarget,
        isPinned: Bool,
        canRename: Bool,
        canDelete: Bool,
        canPlay: Bool = false,
        link: MusicShareLink? = nil
    ) -> CollectionMenu {
        var sections: [[CollectionMenuEntry]] = []
        // Play, Shuffle and Add to Queue come first, as in Spotify's and the Music app's menus.
        if canPlay, let collection = target.playableCollection {
            sections.append([.play, .shuffle, .addToQueue])
            if collection.kind == .album {
                sections.append([.goToArtist])
            }
        }
        // Delete only shows for a playlist the user may also rename, as in the sidebar.
        if case .playlist = target, canRename {
            sections.append(canDelete ? [.editPlaylistName, .deletePlaylist] : [.editPlaylistName])
        }
        if link != nil {
            sections.append([.copyLink])
        }
        sections.append([isPinned ? .unpin : .pin])
        return CollectionMenu(sections: sections, link: link)
    }

    /// The entry's title in this menu: Copy Link says why when there is nothing to copy.
    func title(for entry: CollectionMenuEntry, placement: Placement, locale: Locale? = nil) -> String {
        guard entry == .copyLink, link == .libraryOnly else {
            return Self.title(for: entry, placement: placement, locale: locale)
        }
        guard let locale else { return SpotiglassL10n.string("share.copyLink.libraryOnly") }
        return SpotiglassL10n.string("share.copyLink.libraryOnly", locale: locale)
    }

    func isEnabled(_ entry: CollectionMenuEntry) -> Bool {
        entry != .copyLink || link?.url != nil
    }

    /// Puts the item's link on the clipboard; false when it has none.
    @discardableResult
    func copyLink(to pasteboard: NSPasteboard = .general) -> Bool {
        guard let url = link?.url else { return false }
        MusicShareLink.copy(url.absoluteString, to: pasteboard)
        return true
    }

    /// `locale` is for views that follow a language switch on their own (the pinned rows).
    static func title(for entry: CollectionMenuEntry, placement: Placement, locale: Locale? = nil) -> String {
        let key =
            switch entry {
            case .play: "playback.play"
            case .shuffle: "menu.playback.shuffle"
            case .addToQueue: "browser.addToQueue"
            case .goToArtist: "browser.collection.goToArtist"
            case .copyLink: "share.copyLink"
            case .editPlaylistName: "browser.editPlaylistName"
            case .deletePlaylist: "browser.deletePlaylist"
            case .pin: "browser.pin"
            case .unpin: placement == .sidebar ? "browser.unpin.short" : "browser.unpin"
            }
        guard let locale else { return SpotiglassL10n.string(key) }
        return SpotiglassL10n.string(key, locale: locale)
    }
}

/// Play, Shuffle, Add to Queue and Go to Artist for a whole playlist or album (#1068). The
/// browser makes one, as it owns the player and the queue, and hands it down; without one
/// (nothing can play here) the menus leave those entries out. A class, made once, so handing
/// it down never redraws the cards that read it.
@MainActor
final class CollectionPlaybackActions {
    private let browser: PlaylistBrowserViewModel
    private let playback: PlaybackSessionViewModel
    private weak var queue: QueueViewModel?
    /// The Add to Queue that is running. A new one stops it, so two never feed the queue at once
    /// and a long one can be replaced.
    private var queueTask: Task<Void, Never>?

    init(browser: PlaylistBrowserViewModel, playback: PlaybackSessionViewModel, queue: QueueViewModel) {
        self.browser = browser
        self.playback = playback
        self.queue = queue
    }

    /// Runs `entry` when it is one of the playback entries; false for every other entry.
    @discardableResult
    func perform(_ entry: CollectionMenuEntry, on collection: PlayableCollection) -> Bool {
        let playback = playback
        let browser = browser
        let queue = queue
        switch entry {
        case .play:
            let rows = browser.loadedRows(ofList: collection.id)
            Task { await DetailHeaderPlayback.play(target: collection.playbackTarget(), rows: rows, using: playback) }
        case .shuffle:
            Task { await DetailHeaderPlayback.shuffleAndPlay(target: collection.playbackTarget(), using: playback) }
        case .addToQueue:
            queueTask?.cancel()
            queueTask = Task {
                await browser.enqueueCollection(
                    collection,
                    enqueue: { uris in
                        await queue?.addToQueue(uris: uris) ?? QueueEnqueueResult(requested: uris.count, enqueued: 0)
                    },
                    queueRefusal: { queue?.lastError?.message }
                )
            }
        case .goToArtist:
            Task { await browser.openArtist(ofAlbum: collection) }
        case .editPlaylistName, .deletePlaylist, .copyLink, .pin, .unpin:
            return false
        }
        return true
    }
}

extension EnvironmentValues {
    @Entry var collectionPlaybackActions: CollectionPlaybackActions? = nil
}

/// The menu's buttons. The same list backs the right-click menu and the VoiceOver actions.
struct CollectionMenuItems: View {
    let menu: CollectionMenu
    let placement: CollectionMenu.Placement
    let perform: (CollectionMenuEntry) -> Void

    var body: some View {
        ForEach(Array(menu.sections.enumerated()), id: \.offset) { index, section in
            if index > 0 {
                Divider()
            }
            ForEach(section, id: \.self) { entry in
                Button(
                    menu.title(for: entry, placement: placement),
                    role: entry == .deletePlaylist ? .destructive : nil
                ) {
                    perform(entry)
                }
                .disabled(!menu.isEnabled(entry))
            }
        }
    }
}

extension View {
    /// Right-click menu and VoiceOver actions for a playlist, album or artist shown outside the
    /// sidebar. `nil` (Liked Songs) adds neither: Liked Songs has no menu anywhere.
    /// A card whose actions belong on an inner button passes `includesAccessibilityActions: false`
    /// and puts ``collectionAccessibilityActions(_:browserViewModel:)`` on that button.
    func collectionContextMenu(
        _ target: CollectionMenuTarget?,
        browserViewModel: PlaylistBrowserViewModel,
        includesAccessibilityActions: Bool = true
    ) -> some View {
        modifier(
            CollectionContextMenuModifier(
                target: target,
                browserViewModel: browserViewModel,
                parts: includesAccessibilityActions ? [.menu, .accessibilityActions] : [.menu]
            ))
    }

    /// The menu's entries as VoiceOver actions only, without a right-click menu.
    func collectionAccessibilityActions(
        _ target: CollectionMenuTarget?,
        browserViewModel: PlaylistBrowserViewModel
    ) -> some View {
        modifier(
            CollectionContextMenuModifier(
                target: target,
                browserViewModel: browserViewModel,
                parts: [.accessibilityActions]
            ))
    }
}

struct CollectionContextMenuModifier: ViewModifier {
    struct Parts: OptionSet {
        let rawValue: Int
        static let menu = Parts(rawValue: 1 << 0)
        static let accessibilityActions = Parts(rawValue: 1 << 1)
    }

    let target: CollectionMenuTarget?
    let browserViewModel: PlaylistBrowserViewModel
    let parts: Parts

    /// Acted on here, and read only for whether this target is pinned, so a pin elsewhere leaves
    /// this menu alone; observing the store ran every card's menu on each pin (#852).
    @Environment(\.pinnedItemsStoreReference) private var pinnedStore
    @Environment(\.collectionMenusInNativeTable) private var inNativeTable
    @Environment(\.collectionPlaybackActions) private var playbackActions

    @ViewBuilder
    func body(content: Content) -> some View {
        if let target {
            PinnedValueReader(
                fallback: false,
                value: { [id = target.pinnedItem.id] in $0.isPinned(id: id) },
                content: { isPinned in menuContent(content, target: target, isPinned: isPinned) }
            )
        } else {
            content
        }
    }

    private func menuContent(_ content: Content, target: CollectionMenuTarget, isPinned: Bool) -> some View {
        #if DEBUG
            let _ = ViewBodyTally.record("CollectionContextMenu:\(target.pinnedItem.id)")
        #endif
        let menu = menu(for: target, isPinned: isPinned)
        // Inside the track table the table answers every right-click in a row with one of the
        // row's menus, whichever card was under the pointer (#1055). There the card's own menu
        // opens before the table sees the click.
        let opensBeforeTheTable = parts.contains(.menu) && inNativeTable
        return
            content
            .modifier(
                OptionalContextMenu(isEnabled: parts.contains(.menu) && !opensBeforeTheTable) {
                    CollectionMenuItems(menu: menu, placement: .content) { perform($0, on: target) }
                }
            )
            .background {
                if opensBeforeTheTable {
                    CollectionMenuAnchor(id: target.pinnedItem.id) { appKitMenu(for: target) }
                }
            }
            // Without SwiftUI's menu the card lost VoiceOver's Show Menu (VO-Shift-M); it opens
            // the same menu a right-click does.
            .modifier(
                OptionalShowMenuAction(isEnabled: opensBeforeTheTable) {
                    CollectionMenuAnchorView.showMenu(id: target.pinnedItem.id)
                }
            )
            .accessibilityActions {
                if parts.contains(.accessibilityActions) {
                    ForEach(menu.entries.filter(menu.isEnabled), id: \.self) { entry in
                        Button(menu.title(for: entry, placement: .content)) {
                            perform(entry, on: target)
                        }
                    }
                }
            }
    }

    /// The menu as it is when it opens: pinned or not is read then, not when the card was drawn.
    private func appKitMenu(for target: CollectionMenuTarget) -> NSMenu {
        let isPinned = pinnedStore?.isPinned(id: target.pinnedItem.id) ?? false
        let menu = menu(for: target, isPinned: isPinned)
        return menu.appKitMenu(placement: .content) { perform($0, on: target, menu: menu) }
    }

    private func menu(for target: CollectionMenuTarget, isPinned: Bool) -> CollectionMenu {
        var canRename = false
        var canDelete = false
        if case .playlist(let summary) = target {
            canRename = browserViewModel.canRenamePlaylist(summary)
            canDelete = browserViewModel.canDeletePlaylist(summary)
        }
        return CollectionMenu.menu(
            for: target,
            isPinned: isPinned,
            canRename: canRename,
            canDelete: canDelete,
            canPlay: playbackActions != nil,
            link: MusicShareLink.forPin(target.pinnedItem)
        )
    }

    func perform(_ entry: CollectionMenuEntry, on target: CollectionMenuTarget, menu: CollectionMenu? = nil) {
        if let collection = target.playableCollection, playbackActions?.perform(entry, on: collection) == true {
            return
        }
        switch entry {
        case .play, .shuffle, .addToQueue, .goToArtist:
            return
        case .copyLink:
            (menu ?? self.menu(for: target, isPinned: false)).copyLink()
        case .editPlaylistName:
            guard case .playlist(let summary) = target else { return }
            Task { await browserViewModel.openPlaylistForNameEditing(summary) }
        case .deletePlaylist:
            guard case .playlist(let summary) = target else { return }
            browserViewModel.requestPlaylistDeletion(summary)
        case .pin:
            pinnedStore?.pin(target.pinnedItem)
        case .unpin:
            pinnedStore?.unpin(id: target.pinnedItem.id)
        }
    }
}

private struct OptionalContextMenu<MenuItems: View>: ViewModifier {
    let isEnabled: Bool
    @ViewBuilder let menuItems: () -> MenuItems

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled {
            content.contextMenu { menuItems() }
        } else {
            content
        }
    }
}

// MARK: - Inside the track table (#1055)

extension EnvironmentValues {
    /// True in the rows of a ``TrackListView``: Home's and the artist page's headers sit in the
    /// native track table, and the table picked the menu of a row's first card (or the card at
    /// the same position in another shelf) for a right-click anywhere in it. Recently played
    /// albums offered "Delete playlist…" for a quick-access playlist.
    @Entry var collectionMenusInNativeTable = false
}

extension CollectionMenu {
    /// The same entries as ``CollectionMenuItems``, for a menu AppKit shows.
    func appKitMenu(placement: Placement, perform: @escaping (CollectionMenuEntry) -> Void) -> NSMenu {
        let menu = NSMenu()
        for (index, section) in sections.enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            for entry in section {
                let item = CollectionMenuAppKitItem(title: title(for: entry, placement: placement)) { perform(entry) }
                if !isEnabled(entry) {
                    // Without an action AppKit shows it greyed: it only says why there is no link.
                    item.target = nil
                    item.action = nil
                    item.isEnabled = false
                }
                menu.addItem(item)
            }
        }
        return menu
    }
}

private final class CollectionMenuAppKitItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(choose), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    @objc private func choose() {
        handler()
    }
}

/// Marks where a card is, behind it, so a right-click there opens the card's own menu.
private struct CollectionMenuAnchor: NSViewRepresentable {
    let id: String
    let makeMenu: () -> NSMenu

    func makeNSView(context: Context) -> CollectionMenuAnchorView {
        let view = CollectionMenuAnchorView()
        view.id = id
        view.makeMenu = makeMenu
        return view
    }

    func updateNSView(_ view: CollectionMenuAnchorView, context: Context) {
        view.id = id
        view.makeMenu = makeMenu
    }
}

private struct OptionalShowMenuAction: ViewModifier {
    let isEnabled: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        if isEnabled {
            content.accessibilityAction(.showMenu, action)
        } else {
            content
        }
    }
}

/// A card's place on screen. It never takes a click itself: a right-click (or control-click)
/// over it is caught as the app receives it, before the table under it builds a menu.
final class CollectionMenuAnchorView: NSView {
    fileprivate var id: String?
    fileprivate var makeMenu: (() -> NSMenu)?

    private static let anchors = NSHashTable<CollectionMenuAnchorView>.weakObjects()
    private static var monitor: Any?
    /// Shows the menu. A context menu runs its own event loop until it closes, so tests swap
    /// this to see which menu would open.
    static var present: (NSMenu, NSEvent, NSView) -> Void = { menu, event, view in
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            Self.anchors.remove(self)
            Self.stopMonitoringWhenNoCardIsLeft()
        } else {
            Self.anchors.add(self)
            Self.startMonitoring()
        }
    }

    private static func startMonitoring() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { event in
            MainActor.assumeIsolated { handle(event) }
        }
    }

    private static func stopMonitoringWhenNoCardIsLeft() {
        guard let monitor, anchors.allObjects.isEmpty else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
    }

    /// Opens the menu of the card under a right-click and swallows the click, or lets it through.
    /// The latency probe hands its right-clicks here first, as the app does with a real one.
    static func handle(_ event: NSEvent) -> NSEvent? {
        let opensMenu = event.type == .rightMouseDown || event.modifierFlags.contains(.control)
        guard opensMenu, let window = event.window,
            let anchor = anchor(at: event.locationInWindow, in: window),
            let makeMenu = anchor.makeMenu
        else { return event }
        present(makeMenu(), event, anchor)
        return nil
    }

    /// VoiceOver's Show Menu on a card: its menu opens at the card's lower edge. The same item may
    /// show twice (a playlist in quick access and in Recently played); both have the same menu.
    @discardableResult
    static func showMenu(id: String) -> Bool {
        let shown = anchors.allObjects.filter {
            $0.id == id && $0.window != nil && !$0.isHiddenOrHasHiddenAncestor && !$0.shownRect.isEmpty
        }
        guard let anchor = shown.first(where: { $0.window?.isKeyWindow == true }) ?? shown.first,
            let makeMenu = anchor.makeMenu
        else { return false }
        presentAt(makeMenu(), NSPoint(x: anchor.shownRect.minX, y: anchor.shownRect.minY), anchor)
        return true
    }

    /// Shows the menu for Show Menu, where no click says where. Swapped by tests like ``present``.
    static var presentAt: (NSMenu, NSPoint, NSView) -> Void = { menu, point, view in
        menu.popUp(positioning: nil, at: point, in: view)
    }

    /// The card under `point` (window coordinates), when nothing covers it there: the view the
    /// click lands on must be in the same track table as the card, so a right-click on the
    /// player bar floating over Home stays the player bar's.
    static func anchor(at point: NSPoint, in window: NSWindow) -> CollectionMenuAnchorView? {
        // A sheet or alert in front (Delete playlist…) keeps the cards behind it out of reach.
        guard window.attachedSheet == nil, NSApp.modalWindow == nil,
            let hit = window.contentView?.hitTest(point)
        else { return nil }
        return anchors.allObjects
            .filter { anchor in
                guard anchor.window === window, !anchor.isHiddenOrHasHiddenAncestor,
                    anchor.shownRect.contains(anchor.convert(point, from: nil)),
                    let list = sequence(first: anchor.superview, next: { $0?.superview })
                        .lazy.compactMap({ $0 as? NSTableView }).first?.enclosingScrollView
                else { return false }
                return hit === list || hit.isDescendant(of: list)
            }
            // A card inside a card (none today) would be the one meant.
            .min { $0.shownRect.width * $0.shownRect.height < $1.shownRect.width * $1.shownRect.height }
    }

    /// The part of the card on screen. `visibleRect` alone reaches past the bounds of a view that
    /// doesn't clip to them, which no view does by default since macOS 14.
    private var shownRect: NSRect {
        bounds.intersection(visibleRect)
    }
}

// MARK: - Copy Link (#1067)

/// Copy Link for one item, greyed with the reason when it has no public link.
struct CopyLinkMenuItem: View {
    let link: MusicShareLink

    var body: some View {
        switch link {
        case .link(let url):
            Button(SpotiglassL10n.string("share.copyLink")) {
                MusicShareLink.copy(url.absoluteString)
            }
        case .libraryOnly:
            Button(SpotiglassL10n.string("share.copyLink.libraryOnly")) {}
                .disabled(true)
        }
    }
}

/// Copy Link in a song menu. For a selection of several songs it copies one link per line, leaving
/// out the songs that have none; those are looked up when it's chosen, not each time the menu is
/// built for every selected row (#694).
struct SongsCopyLinkMenuItem: View {
    let uris: [String?]

    var body: some View {
        if uris.count == 1 {
            if let link = MusicShareLink.forURI(uris[0]) {
                CopyLinkMenuItem(link: link)
            }
        } else if uris.contains(where: { MusicPlayableURI.canonical($0) != nil }) {
            Button(SpotiglassL10n.string("share.copyLinks")) {
                // None of them has a public link: the Mac's alert sound says nothing was copied.
                if !Self.copy(uris) { NSSound.beep() }
            }
        }
    }

    /// One link per line; false when none of the songs has one.
    @discardableResult
    static func copy(_ uris: [String?], to pasteboard: NSPasteboard = .general) -> Bool {
        guard let text = MusicShareLink.clipboardText(for: uris.map { MusicShareLink.forURI($0) }) else {
            return false
        }
        MusicShareLink.copy(text, to: pasteboard)
        return true
    }
}
