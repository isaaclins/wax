import SwiftUI

/// The one row layout of the sidebar (#444): a tile, a title with an optional subtitle under it,
/// and what the row needs to say about itself at the trailing end.
///
/// Every row used to be shaped on its own: Search and Home were slim system labels with a
/// glyph, playlists and pins tall rows with a 48 pt cover, and each badge sat on the cover. Now
/// every row has the same height and tile size, so tiles, titles and subtitles form straight
/// columns down the whole sidebar, the way the rows of Finder, Music and Spotify's library do.
struct SidebarRow<Artwork: View, Title: View, Accessory: View>: View {
    var subtitle: String?
    @ViewBuilder let artwork: () -> Artwork
    @ViewBuilder let title: () -> Title
    @ViewBuilder let accessory: () -> Accessory

    init(
        subtitle: String? = nil,
        @ViewBuilder artwork: @escaping () -> Artwork,
        @ViewBuilder title: @escaping () -> Title,
        @ViewBuilder accessory: @escaping () -> Accessory = { EmptyView() }
    ) {
        self.subtitle = subtitle
        self.artwork = artwork
        self.title = title
        self.accessory = accessory
    }

    var body: some View {
        HStack(spacing: SpotiglassDesign.spacingXS) {
            artwork()
                .frame(width: Self.artworkSize, height: Self.artworkSize)
            VStack(alignment: .leading, spacing: SpotiglassDesign.spacingHalf) {
                title()
                    .font(.body)
                    .lineLimit(1)
                if let subtitle {
                    // A count still loading (or unknown) leaves the line blank but keeps its
                    // height, so rows don't jump when the count arrives.
                    Text(subtitle.nonEmptyLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            accessory()
        }
        // A floor, not a cap: content that ever outgrows it makes the row taller instead of
        // drawing over the next one, and `SidebarRowLayoutTests` notices.
        .frame(minHeight: SpotiglassDesign.Layout.sidebarRowHeight)
        .contentShape(Rectangle())
    }

    static var artworkSize: CGFloat { SpotiglassDesign.Layout.sidebarRowArtworkSize }
}

/// What a sidebar row says about itself at its trailing end, where Music and Spotify put it,
/// instead of on the cover: pinned, and now playing.
struct SidebarRowStatus: View {
    var isPinned = false
    var isNowPlaying = false
    var isPlaying = false

    var body: some View {
        if isPinned || isNowPlaying {
            HStack(spacing: SpotiglassDesign.spacingXS) {
                if isPinned {
                    Image(systemName: "pin.fill")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .help(SpotiglassL10n.string("browser.pinned"))
                }
                if isNowPlaying {
                    PlayingWaveformIcon(isPlaying: isPlaying)
                }
            }
            .accessibilityHidden(true)
        }
    }
}

/// The tile of a sidebar row that has a symbol instead of a cover (Search, Home, Liked Songs).
///
/// Search and Home drew a 24 pt app-icon squircle in the middle of the 32 pt cover column, and
/// Liked Songs a 32 pt cover-cornered tile whose heart was outlined until the row was selected,
/// so the three never lined up with each other or with the covers (#1047). Now they are one
/// tile: the cover's size and corners, the same glyph size and weight, filled, and the same
/// whether the row is selected or not (the row's highlight shows the selection).
struct SidebarSymbolTile: View {
    let systemImage: String
    let color: WaxLook.TileColor

    var body: some View {
        WaxIconTile(
            systemImage: systemImage, color: color, size: SpotiglassDesign.Layout.sidebarRowArtworkSize,
            cornerRadius: SpotiglassDesign.cornerXS)
    }
}

/// A sidebar destination without artwork of its own (Search, Home): a glossy icon tile in the
/// cover's column, so its title lines up with the covers below it (#444, #976, #1047).
struct SidebarDestinationRow<Accessory: View>: View {
    let titleKey: String
    let systemImage: String
    let tileColor: WaxLook.TileColor
    @ViewBuilder let accessory: () -> Accessory

    init(
        titleKey: String,
        systemImage: String,
        tileColor: WaxLook.TileColor,
        @ViewBuilder accessory: @escaping () -> Accessory = { EmptyView() }
    ) {
        self.titleKey = titleKey
        self.systemImage = systemImage
        self.tileColor = tileColor
        self.accessory = accessory
    }

    var body: some View {
        SidebarRow {
            SidebarSymbolTile(systemImage: systemImage, color: tileColor)
        } title: {
            L10nText(titleKey)
        } accessory: {
            accessory()
        }
        .accessibilityElement(children: .combine)
    }
}

/// Search, with the shortcut that searches from anywhere beside it: the command palette's, as
/// the keymap has it, so a rebind moves it (#976).
struct SearchSidebarRow: View {
    var keymapStore: CommandPaletteKeymapStore?

    var body: some View {
        SidebarDestinationRow(titleKey: "browser.search", systemImage: "magnifyingglass", tileColor: .gray) {
            if let keymapStore {
                SidebarShortcutCap(keymapStore: keymapStore, commandID: CommandPaletteCommandID.openPalette)
            }
        }
    }
}

/// The cap reads the keymap on its own, so a rebind redraws it and not the sidebar.
private struct SidebarShortcutCap: View {
    @ObservedObject var keymapStore: CommandPaletteKeymapStore
    let commandID: String

    var body: some View {
        if let shortcut = keymapStore.primaryShortcut(for: commandID) {
            WaxShortcutCap(shortcut: shortcut)
                .accessibilityHidden(true)
        }
    }
}

struct LibraryHomeSidebarRow: View {
    var body: some View {
        SidebarDestinationRow(titleKey: "browser.home", systemImage: "house.fill", tileColor: .blue)
    }
}

struct PinnedSidebarLibraryRow: View {
    let item: PinnedItem
    var isAwayFromThisMac = false
    /// Not observed: the row shows `item` and only acts on the pins, so a new pin elsewhere
    /// doesn't render every pinned row again (#797).
    @Environment(\.pinnedItemsStoreReference) private var pinnedStore
    @Environment(\.spotiglassLocale) private var spotiglassLocale
    @Environment(\.collectionPlaybackActions) private var playbackActions

    var body: some View {
        #if DEBUG
            let _ = ViewBodyTally.record("PinnedSidebarLibraryRow:\(item.id)")
        #endif
        PinnedRowView(
            item: item,
            isAwayFromThisMac: isAwayFromThisMac,
            onUnpin: { pinnedStore?.unpin(id: item.id) }
        )
        .contextMenu {
            // A pinned playlist or album plays, shuffles and queues like its card (#1068), and
            // every pin but Liked Songs has Copy Link (#1067).
            let collection = playbackActions == nil ? nil : PlayableCollection(pin: item, artists: [])
            let menu = CollectionMenu.menu(
                for: .pinnable(item), isPinned: true, canRename: false, canDelete: false,
                canPlay: collection != nil, link: MusicShareLink.forPin(item))
            ForEach(Array(menu.sections.dropLast().enumerated()), id: \.offset) { _, section in
                ForEach(section, id: \.self) { entry in
                    Button(menu.title(for: entry, placement: .sidebar, locale: spotiglassLocale)) {
                        if entry == .copyLink {
                            menu.copyLink()
                        } else if let collection {
                            playbackActions?.perform(entry, on: collection)
                        }
                    }
                    .disabled(!menu.isEnabled(entry))
                }
                Divider()
            }
            Button(SpotiglassL10n.string("browser.unpin.short", locale: spotiglassLocale)) {
                pinnedStore?.unpin(id: item.id)
            }
        }
    }
}
