import SwiftUI

/// The sort button beside Play and Shuffle on a playlist page (#1052): the playlist's own order,
/// or its songs by title, artist, album or length, either way round. A standard menu button, so
/// the keyboard reaches it like Play and Shuffle (Tab with keyboard navigation on), Space opens
/// it, and the arrow keys and Return pick.
struct PlaylistTrackSortMenu: View {
    let sort: PlaylistTrackSort
    let setSort: (PlaylistTrackSort) -> Void

    var body: some View {
        Menu {
            Picker(SpotiglassL10n.string("playlist.sort.menu"), selection: keyBinding) {
                Text(SpotiglassL10n.string("playlist.sort.playlistOrder"))
                    .tag(PlaylistTrackSort.Key?.none)
                ForEach(PlaylistTrackSort.Key.allCases) { key in
                    Text(SpotiglassL10n.string(key.titleKey)).tag(PlaylistTrackSort.Key?.some(key))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()

            Divider()

            Picker(SpotiglassL10n.string("playlist.sort.direction"), selection: ascendingBinding) {
                Text(SpotiglassL10n.string("playlist.sort.ascending")).tag(true)
                Text(SpotiglassL10n.string("playlist.sort.descending")).tag(false)
            }
            .pickerStyle(.inline)
            .labelsHidden()
            .disabled(sort.isPlaylistOrder)
        } label: {
            // The arrow says which way round a sorted page runs, without opening the menu.
            Label(currentTitle, systemImage: symbolName)
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .controlSize(.regular)
        .fixedSize()
        .help(SpotiglassL10n.string("playlist.sort.menu"))
        .accessibilityLabel(SpotiglassL10n.string("playlist.sort.menu"))
        .accessibilityValue(accessibilityValue)
    }

    private var symbolName: String {
        guard !sort.isPlaylistOrder else { return "arrow.up.arrow.down" }
        return sort.ascending ? "arrow.up" : "arrow.down"
    }

    private var currentTitle: String {
        SpotiglassL10n.string(sort.key?.titleKey ?? "playlist.sort.playlistOrder")
    }

    private var accessibilityValue: String {
        guard !sort.isPlaylistOrder else { return currentTitle }
        let direction = SpotiglassL10n.string(sort.ascending ? "playlist.sort.ascending" : "playlist.sort.descending")
        return "\(currentTitle), \(direction)"
    }

    private var keyBinding: Binding<PlaylistTrackSort.Key?> {
        Binding(
            get: { sort.key },
            set: { key in
                var next = sort
                // Back to the playlist's order also forgets the direction, so the next column
                // starts from A to Z again.
                next.key = key
                if key == nil { next.ascending = true }
                setSort(next)
            })
    }

    private var ascendingBinding: Binding<Bool> {
        Binding(
            get: { sort.ascending },
            set: { ascending in
                var next = sort
                next.ascending = ascending
                setSort(next)
            })
    }
}

/// Runs its content again when a playlist page's sort changes (#1052), so only the page that
/// shows the sort observes it.
struct PlaylistTrackSortReader<Content: View>: View {
    @ObservedObject var sorts: PlaylistTrackSorts
    @ViewBuilder let content: (PlaylistTrackSorts) -> Content

    var body: some View {
        content(sorts)
    }
}
