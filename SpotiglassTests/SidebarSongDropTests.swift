import AppKit
import CoreTransferable
import UniformTypeIdentifiers
import XCTest

@testable import Spotiglass

/// Songs dropped on a playlist in the sidebar go into it, as with Add to Playlist (#1058).
/// Before, the drop was only the sidebar's pin drop: the song was pinned whichever playlist it
/// landed on.
@MainActor
final class SidebarSongDropTests: XCTestCase {
    /// A song row's drag, as a drop reads it: a playlist row can take it as a song. An album,
    /// artist or playlist dragged the same way offers no song, so the row doesn't take it and it
    /// still pins.
    func testASongsDragOffersTheSongAndOtherDragsDoNot() async throws {
        let track = try Self.song("song-1")
        let songDrag = NSItemProvider()
        let songTransfer = PinnedItemTransfer(item: .track(track))
        songDrag.register(songTransfer)
        XCTAssertTrue(songDrag.hasItemConformingToTypeIdentifier(UTType.spotiglassSong.identifier))
        XCTAssertTrue(
            songDrag.hasItemConformingToTypeIdentifier(UTType.spotiglassPinnedItem.identifier),
            "dropped anywhere else on the sidebar it still pins")
        let song = try await Self.load(SongDragTransfer.self, from: songDrag)
        XCTAssertEqual(song.uri, "spotify:track:song-1")

        let playlistDrag = NSItemProvider()
        let playlist = PlaylistBrowsingTestFixtures.playlist(id: "X", name: "Road Trip")
        let playlistTransfer = PinnedItemTransfer(item: .playlist(playlist))
        playlistDrag.register(playlistTransfer)
        XCTAssertFalse(playlistDrag.hasItemConformingToTypeIdentifier(UTType.spotiglassSong.identifier))
        XCTAssertTrue(playlistDrag.hasItemConformingToTypeIdentifier(UTType.spotiglassPinnedItem.identifier))
    }

    /// What a playlist row reads at the drop: the drag pasteboard, one item per dragged song, with
    /// the bytes the song's drag exports. (The item providers SwiftUI passes the drop carry no
    /// types for a drag out of a track list, so reading those got nothing.)
    func testTheDropReadsEverySongOnTheDragPasteboard() async throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("SidebarSongDropTests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        var items: [NSPasteboardItem] = []
        for id in ["a", "b"] {
            let provider = NSItemProvider()
            let transfer = PinnedItemTransfer(item: .track(try Self.song(id)))
            provider.register(transfer)
            let item = NSPasteboardItem()
            for type in [UTType.spotiglassPinnedItem, .spotiglassSong] {
                item.setData(
                    try await Self.data(type, from: provider), forType: NSPasteboard.PasteboardType(type.identifier))
            }
            items.append(item)
        }
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects(items))

        XCTAssertEqual(SongDragTransfer.songs(on: pasteboard).map(\.uri), ["spotify:track:a", "spotify:track:b"])

        // An album's drag carries only the pin: nothing for a playlist row to add.
        pasteboard.clearContents()
        let album = NSPasteboardItem()
        album.setData(Data("{}".utf8), forType: NSPasteboard.PasteboardType(UTType.spotiglassPinnedItem.identifier))
        pasteboard.writeObjects([album])
        XCTAssertEqual(SongDragTransfer.songs(on: pasteboard), [])
    }

    /// A song dragged out of a track list and dropped on the sidebar (not on a playlist I can
    /// edit) pins (#1081). The drop is read the way a real drag delivers it: the item providers
    /// SwiftUI hands the drop carry no types, and the drag pasteboard holds the pin and the song.
    /// Before, the sidebar read only the providers, got nothing, and the song never pinned.
    func testASongDroppedFromATrackListPins() async throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("SidebarPinDropTests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        let song = PinnedItemTransfer(item: .track(try Self.song("song-1")))
        let songItem = try await Self.dragItem(song)
        XCTAssertTrue(pasteboard.writeObjects([songItem]))
        let typelessProviders = [NSItemProvider()]
        XCTAssertFalse(
            typelessProviders[0].hasItemConformingToTypeIdentifier(UTType.spotiglassPinnedItem.identifier),
            "what SwiftUI hands the drop for a track list's drag")

        var pinned: [PinnedItemTransfer] = []
        let took = SidebarPinDrop.take(typelessProviders, pasteboard: pasteboard) { transfers in
            pinned.append(contentsOf: transfers)
            return true
        }

        XCTAssertTrue(took)
        XCTAssertEqual(pinned, [song])
    }

    /// Albums, artists and playlists dragged onto the sidebar still pin, whether the drag left
    /// them on the pasteboard or only in the drop's item providers.
    func testAlbumsArtistsAndPlaylistsStillPin() async throws {
        let album = PinnedItemTransfer(
            item: PinnedItem(
                id: "album-1", kind: .album, title: "Album", subtitle: "Artist", artworkURL: nil,
                spotifyURI: "spotify:album:album-1", isStale: false))
        let artist = PinnedItemTransfer(
            item: .artist(MusicArtist(id: "artist-1", name: "M83", imageURL: nil, uri: "spotify:artist:artist-1")))
        let playlist = PinnedItemTransfer(
            item: .playlist(PlaylistBrowsingTestFixtures.playlist(id: "X", name: "Road Trip")))

        let pasteboard = NSPasteboard(name: NSPasteboard.Name("SidebarPinDropTests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        for transfer in [album, artist, playlist] {
            pasteboard.clearContents()
            let item = try await Self.dragItem(transfer)
            XCTAssertTrue(pasteboard.writeObjects([item]))
            var pinned: [PinnedItemTransfer] = []
            XCTAssertTrue(
                SidebarPinDrop.take([], pasteboard: pasteboard) {
                    pinned += $0
                    return true
                })
            XCTAssertEqual(pinned, [transfer], "from the pasteboard: \(transfer.item.kind)")
        }

        pasteboard.clearContents()
        for transfer in [album, artist, playlist] {
            let provider = NSItemProvider()
            provider.register(transfer)
            let loaded = expectation(description: "pinned from the item provider")
            var pinned: [PinnedItemTransfer] = []
            XCTAssertTrue(
                SidebarPinDrop.take([provider], pasteboard: pasteboard) {
                    pinned += $0
                    loaded.fulfill()
                    return true
                })
            await fulfillment(of: [loaded], timeout: 5)
            XCTAssertEqual(pinned, [transfer], "from the item provider: \(transfer.item.kind)")
        }

        // A drop that holds nothing to pin isn't taken.
        XCTAssertFalse(SidebarPinDrop.take([NSItemProvider()], pasteboard: pasteboard) { _ in true })
    }

    /// Only playlists Add to Playlist lists take a drop: mine, not someone else's I follow.
    func testOnlyMyPlaylistsTakeADrop() {
        let mine = PlaylistBrowsingTestFixtures.playlist(id: "mine", name: "Road Trip")
        let followed = MusicPlaylistSummary(
            id: "theirs", name: "Their Mix", ownerID: "someone-else", ownerName: "Someone", imageURL: nil,
            trackCount: 3, snapshotID: "s")
        let viewModel = PlaylistBrowserViewModel(
            api: MockBrowsingAPI(playlistResults: [], trackResults: [:]), cache: MockBrowsingCache())
        viewModel.currentUserID = mine.ownerID
        viewModel.playlistsByID = [mine.id: mine, followed.id: followed]
        viewModel.playlistState = .loaded([PlaylistRowViewModel(mine), PlaylistRowViewModel(followed)])

        XCTAssertTrue(viewModel.acceptsSongDrops(playlistID: mine.id))
        XCTAssertFalse(viewModel.acceptsSongDrops(playlistID: followed.id))
        XCTAssertEqual(
            viewModel.userOwnedPlaylistsForMenu(excludingPlaylistID: nil).map(\.id), [mine.id],
            "the same playlists as Add to Playlist")

        // With Road Trip open, the songs dragged are Road Trip's own: its row doesn't take them,
        // as Add to Playlist doesn't list it there.
        viewModel.detailState = .loaded(
            .playlist(PlaylistDetailViewModel(playlist: PlaylistRowViewModel(mine), tracks: [])))
        XCTAssertFalse(viewModel.acceptsSongDrops(playlistID: mine.id))
        XCTAssertEqual(viewModel.userOwnedPlaylistsForMenu(excludingPlaylistID: mine.id).map(\.id), [])
    }

    /// Two selected songs dropped on Road Trip: one `POST /v1/playlists/X/items` with both, and
    /// the note Add to Playlist shows.
    func testDroppingTwoSongsAddsThemLikeAddToPlaylist() async throws {
        let http = RoutedHTTPClient()
        var posted: [(path: String, uris: [String])] = []
        http.route = { request in
            if request.httpMethod == "POST" {
                let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                posted.append((request.url?.path ?? "", body?["uris"] as? [String] ?? []))
                return .json(#"{"snapshot_id": "s2"}"#, statusCode: 201)
            }
            return .json("[]")
        }
        let client = SpotifyAPIClient(tokenProvider: StaticSpotifyAccessTokenProvider(token: "token"), httpClient: http)
        let playlist = PlaylistBrowsingTestFixtures.playlist(id: "X", name: "Road Trip")
        let viewModel = PlaylistBrowserViewModel(api: client, cache: DisabledBrowsingCache())
        viewModel.currentUserID = playlist.ownerID
        viewModel.playlistsByID = [playlist.id: playlist]
        viewModel.playlistState = .loaded([PlaylistRowViewModel(playlist)])

        var drags: [NSItemProvider] = []
        for id in ["a", "b"] {
            let provider = NSItemProvider()
            // `register` reads its argument later, off the main actor: build it first.
            let transfer = PinnedItemTransfer(item: .track(try Self.song(id)))
            provider.register(transfer)
            drags.append(provider)
        }
        var songs: [SongDragTransfer] = []
        for drag in drags { songs.append(try await Self.load(SongDragTransfer.self, from: drag)) }
        await viewModel.addDroppedSongs(songs, playlistID: playlist.id, playlistName: playlist.name)

        XCTAssertEqual(posted.map(\.path), ["/v1/playlists/X/items"])
        XCTAssertEqual(posted.first?.uris, ["spotify:track:a", "spotify:track:b"])
        XCTAssertEqual(viewModel.trackMutationToast?.text, "Added 2 tracks to Road Trip")
    }

    /// The track table drags only the row under the pointer. Dragged from one of two selected
    /// songs, the drop adds both, in list order, as Add to Playlist on that row would; a song
    /// outside the selection goes in alone.
    func testADragFromASelectedSongAddsTheWholeSelection() async throws {
        let http = RoutedHTTPClient()
        var posted: [[String]] = []
        http.route = { request in
            if request.httpMethod == "POST" {
                let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                posted.append(body?["uris"] as? [String] ?? [])
                return .json(#"{"snapshot_id": "s2"}"#, statusCode: 201)
            }
            return .json("[]")
        }
        let client = SpotifyAPIClient(tokenProvider: StaticSpotifyAccessTokenProvider(token: "token"), httpClient: http)
        let open = PlaylistBrowsingTestFixtures.playlist(id: "O", name: "Night Drive")
        let target = PlaylistBrowsingTestFixtures.playlist(id: "X", name: "Road Trip")
        let viewModel = PlaylistBrowserViewModel(api: client, cache: DisabledBrowsingCache())
        viewModel.currentUserID = target.ownerID
        viewModel.playlistsByID = [open.id: open, target.id: target]
        viewModel.playlistState = .loaded([PlaylistRowViewModel(open), PlaylistRowViewModel(target)])
        let rows = TrackRowViewModel.numberedPlaylistRows(
            ["a", "b", "c"].map { PlaylistBrowsingTestFixtures.track(id: $0) })
        viewModel.detailState = .loaded(
            .playlist(PlaylistDetailViewModel(playlist: PlaylistRowViewModel(open), tracks: rows)))
        viewModel.selectedDetailTrackIDs = [rows[0].id, rows[2].id]

        await viewModel.addDroppedSongs(
            [SongDragTransfer(uri: "spotify:track:c")], playlistID: target.id, playlistName: target.name)
        await viewModel.addDroppedSongs(
            [SongDragTransfer(uri: "spotify:track:b")], playlistID: target.id, playlistName: target.name)

        XCTAssertEqual(posted, [["spotify:track:a", "spotify:track:c"], ["spotify:track:b"]])
        XCTAssertEqual(viewModel.trackMutationToast?.text, "Added 1 track to Road Trip")
    }

    private static func song(_ id: String) throws -> MusicTrack {
        guard case .track(let track) = PlaylistBrowsingTestFixtures.track(id: id).content else {
            throw XCTSkip("the fixture is not a song")
        }
        return track
    }

    /// One dragged row as the drag pasteboard holds it: every type the row's drag exports, with
    /// the bytes it exports for each.
    private static func dragItem(_ transfer: PinnedItemTransfer) async throws -> NSPasteboardItem {
        let provider = NSItemProvider()
        provider.register(transfer)
        let item = NSPasteboardItem()
        for type in [UTType.spotiglassPinnedItem, .spotiglassSong]
        where provider.hasItemConformingToTypeIdentifier(type.identifier) {
            item.setData(try await data(type, from: provider), forType: NSPasteboard.PasteboardType(type.identifier))
        }
        return item
    }

    private static func data(_ type: UTType, from provider: NSItemProvider) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, error in
                if let data {
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown))
                }
            }
        }
    }

    private static func load<T: Transferable & Sendable>(_ type: T.Type, from provider: NSItemProvider) async throws
        -> T
    {
        try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadTransferable(type: type) { continuation.resume(with: $0) }
        }
    }
}
