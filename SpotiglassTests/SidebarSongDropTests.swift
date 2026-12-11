import AppKit
import Combine
import CoreTransferable
import SwiftUI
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

    /// Dragged from one of two selected songs, the drop adds both, in list order, as Add to
    /// Playlist on that row would, whether the drag carries both rows or only the one it started
    /// on; a song outside the selection goes in alone.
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

    /// An album card from Home or an artist page dropped on a playlist of mine adds the album's
    /// songs instead of pinning the album (#1136). Read the way a real drag delivers it: from the
    /// drag pasteboard, else from the drop's item providers. Songs still go in as songs, and an
    /// artist or a playlist dropped on the row still pins.
    func testAnAlbumDroppedOnMyPlaylistAddsItsSongsAndArtistsStillPin() async throws {
        let album = PinnedItemTransfer(item: Self.album)
        let artist = PinnedItemTransfer(
            item: .artist(MusicArtist(id: "artist-1", name: "M83", imageURL: nil, uri: "spotify:artist:artist-1")))
        let song = PinnedItemTransfer(item: .track(try Self.song("song-1")))
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("PlaylistRowDropTests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }

        func drop(_ transfer: PinnedItemTransfer) async throws -> (
            songs: [SongDragTransfer], albums: [PinnedItem], pinned: [PinnedItemTransfer]
        ) {
            let item = try await Self.dragItem(transfer)
            pasteboard.clearContents()
            XCTAssertTrue(pasteboard.writeObjects([item]))
            var songs: [SongDragTransfer] = []
            var albums: [PinnedItem] = []
            var pinned: [PinnedItemTransfer] = []
            let took = SidebarPinDrop.takeOnPlaylist(
                [], pasteboard: pasteboard, addSongs: { songs += $0 }, addAlbums: { albums += $0 },
                pin: {
                    pinned += $0
                    return true
                })
            XCTAssertTrue(took, "\(transfer.item.kind)")
            return (songs, albums, pinned)
        }

        let albumDrop = try await drop(album)
        XCTAssertEqual(albumDrop.albums, [Self.album], "the album's songs go in")
        XCTAssertEqual(albumDrop.pinned, [], "the album isn't pinned")
        let artistDrop = try await drop(artist)
        XCTAssertEqual(artistDrop.pinned, [artist])
        XCTAssertEqual(artistDrop.albums, [])
        let songDrop = try await drop(song)
        XCTAssertEqual(songDrop.songs.map(\.uri), ["spotify:track:song-1"])
        XCTAssertEqual(songDrop.pinned, [])

        // Only in the drop's item providers: the album still adds its songs once they load.
        pasteboard.clearContents()
        let provider = NSItemProvider()
        provider.register(album)
        let loaded = expectation(description: "the album loaded from the item provider")
        var albums: [PinnedItem] = []
        XCTAssertTrue(
            SidebarPinDrop.takeOnPlaylist(
                [provider], pasteboard: pasteboard, addSongs: { _ in XCTFail("no songs") },
                addAlbums: {
                    albums += $0
                    loaded.fulfill()
                },
                pin: { _ in
                    XCTFail("an album dropped on my playlist isn't pinned")
                    return true
                }))
        await fulfillment(of: [loaded], timeout: 5)
        XCTAssertEqual(albums, [Self.album])
    }

    /// The album's songs go into the playlist in the album's order, in one add, with the note Add
    /// to Playlist shows; a line says at once that the drop arrived.
    func testDroppingAnAlbumAddsItsSongsInOrder() async {
        let songs = (1...3).map {
            PlaylistBrowsingTestFixtures.fallbackTrack(id: "s\($0)", name: "Song \($0)", artistId: "artist")
        }
        let playlist = PlaylistBrowsingTestFixtures.playlist(id: "X", name: "Road Trip")
        let api = MockBrowsingAPI(
            playlistResults: [.success([playlist])], trackResults: [:],
            albumTracksHandler: { id, _, _ in id == "album-1" ? songs : [] })
        let viewModel = PlaylistBrowserViewModel(api: api, cache: MockBrowsingCache())
        viewModel.currentUserID = playlist.ownerID
        viewModel.playlistsByID = [playlist.id: playlist]
        viewModel.playlistState = .loaded([PlaylistRowViewModel(playlist)])

        var notes: [String] = []
        let watch = viewModel.$trackMutationToast.sink { if let text = $0?.text { notes.append(text) } }
        defer { watch.cancel() }
        await viewModel.addDroppedAlbums([Self.album], playlistID: playlist.id, playlistName: playlist.name)

        XCTAssertEqual(api.addTracksCalls.map(\.playlistID), ["X"])
        XCTAssertEqual(api.addTracksCalls.first?.uris, ["spotify:track:s1", "spotify:track:s2", "spotify:track:s3"])
        XCTAssertEqual(notes.first, "Adding “Album” to Road Trip…")
        XCTAssertEqual(notes.last, "Added 3 tracks to Road Trip")
    }

    /// A box set longer than the album page reads (six pages of 50): every song goes in, read page
    /// after page from Spotify until it says there are no more. Before, the songs past 300 were
    /// left out and the note still said "Added 300 tracks".
    func testDroppingAnAlbumLongerThanSixPagesAddsEverySong() async throws {
        let songCount = 301
        let http = RoutedHTTPClient()
        var posted: [String] = []
        var albumPages = 0
        http.route = { request in
            let url = request.url
            if request.httpMethod == "POST" {
                let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                posted += body?["uris"] as? [String] ?? []
                return .json(#"{"snapshot_id": "s2"}"#, statusCode: 201)
            }
            guard url?.path == "/v1/albums/box/tracks" else { return .json("{}", statusCode: 404) }
            albumPages += 1
            let query = URLComponents(url: url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let offset = Int(query.first { $0.name == "offset" }?.value ?? "0") ?? 0
            let ids = (offset..<min(offset + 50, songCount)).map { "t\($0)" }
            let items = ids.map {
                #"{"id": "\#($0)", "name": "S", "artists": [], "album": {"images": []}, "duration_ms": 1, "explicit": false, "uri": "spotify:track:\#($0)"}"#
            }
            let next =
                offset + 50 < songCount
                ? "\"https://api.spotify.com/v1/albums/box/tracks?offset=\(offset + 50)&limit=50\"" : "null"
            return .json(
                #"{"limit": 50, "offset": \#(offset), "total": \#(songCount), "next": \#(next), "items": [\#(items.joined(separator: ","))]}"#
            )
        }
        let client = SpotifyAPIClient(tokenProvider: StaticSpotifyAccessTokenProvider(token: "token"), httpClient: http)
        let playlist = PlaylistBrowsingTestFixtures.playlist(id: "X", name: "Road Trip")
        let viewModel = PlaylistBrowserViewModel(api: client, cache: DisabledBrowsingCache())
        viewModel.currentUserID = playlist.ownerID
        viewModel.playlistsByID = [playlist.id: playlist]
        let box = PinnedItem.album(
            MusicAlbum(id: "box", name: "Box Set", artists: ["Artist"], imageURL: nil, uri: "spotify:album:box"))

        await viewModel.addDroppedAlbums([box], playlistID: playlist.id, playlistName: playlist.name)

        XCTAssertEqual(albumPages, 7)
        XCTAssertEqual(posted, (0..<songCount).map { "spotify:track:t\($0)" })
        XCTAssertEqual(viewModel.trackMutationToast?.text, "Added 301 tracks to Road Trip")

        // With the box set's page open, showing 299 of the 300 songs an album page reads (Spotify
        // leaves out a song it can't read): the add still reads the whole album instead of taking
        // the page's songs, which can't tell that the album goes on.
        let shown = TrackRowViewModel.numberedTopTracks(
            (0..<299).map {
                PlaylistBrowsingTestFixtures.fallbackTrack(id: "t\($0)", name: "S", artistId: "artist")
            })
        viewModel.detailState = .loaded(
            .playlist(
                PlaylistDetailViewModel(
                    playlist: PlaylistRowViewModel(
                        albumDisplayName: "Box Set", artistsDisplay: "Artist", totalTrackCount: shown.count,
                        artworkURL: nil, albumID: "box"),
                    tracks: shown)))
        posted = []
        albumPages = 0

        await viewModel.addDroppedAlbums([box], playlistID: playlist.id, playlistName: playlist.name)

        XCTAssertEqual(albumPages, 7, "read from the service, not the open page")
        XCTAssertEqual(posted, (0..<songCount).map { "spotify:track:t\($0)" })

        // Add to Queue on the open page still takes its songs as they are, with no read: it puts
        // in at most 100 songs, all of them on the page.
        albumPages = 0
        var queued: [String] = []
        let collection = try XCTUnwrap(CollectionMenuTarget.album(box, artists: []).playableCollection)
        await viewModel.enqueueCollection(collection) { uris in
            queued = uris
            return QueueEnqueueResult(requested: uris.count, enqueued: uris.count)
        }
        XCTAssertEqual(albumPages, 0, "the open page's songs, not a read")
        XCTAssertEqual(queued, (0..<PlaylistBrowserViewModel.collectionQueueLimit).map { "spotify:track:t\($0)" })
    }

    /// An album whose songs can't be loaded adds nothing and says so, naming both.
    func testAnAlbumWhoseSongsDontLoadAddsNothingAndSaysSo() async {
        let playlist = PlaylistBrowsingTestFixtures.playlist(id: "X", name: "Road Trip")
        let api = MockBrowsingAPI(
            playlistResults: [.success([playlist])], trackResults: [:],
            albumTracksHandler: { _, _, _ in throw URLError(.notConnectedToInternet) })
        let viewModel = PlaylistBrowserViewModel(api: api, cache: MockBrowsingCache())
        viewModel.currentUserID = playlist.ownerID
        viewModel.playlistsByID = [playlist.id: playlist]

        await viewModel.addDroppedAlbums([Self.album], playlistID: playlist.id, playlistName: playlist.name)

        XCTAssertTrue(api.addTracksCalls.isEmpty)
        XCTAssertEqual(
            viewModel.trackMutationToast?.text, "Couldn't load the songs of “Album”, so nothing was added to Road Trip."
        )
    }

    /// An album as a Home card or a search card drags it.
    private static let album = PinnedItem.album(
        MusicAlbum(id: "album-1", name: "Album", artists: ["Artist"], imageURL: nil, uri: "spotify:album:album-1"))

    /// Songs dragged out of a playlist one after another, each to a sidebar playlist (#1134). Each
    /// drag is the table's own: when the table starts a drag it asks each dragged row for what goes
    /// on the drag pasteboard, and each row hands it its song. Selected songs go together, and the
    /// rows under the artist's "In your library" title drag the same way.
    ///
    /// Before, the drag was inside the row, and SwiftUI ran it next to the table's: the row gave
    /// the table nothing but a placeholder for its reorder. The table got the mouse-down after
    /// SwiftUI's drag had started, so a drop left it waiting for a mouse-up the drop had taken,
    /// and the next press finished that drag instead of starting its own: the next drag went
    /// nowhere, and a later one moved or added the song of the drag before.
    func testEachDragOutOfATrackListIsTheTablesOwnAndCarriesItsSongs() throws {
        let songs = (1...6).map { Self.row("song-\($0)", position: $0) }
        let library = (1...2).map { Self.row("saved-\($0)", position: $0) }
        let store = PinnedItemsStore(cache: InMemoryPinnedItemsCache())
        store.bind(userID: "sidebar-song-drop-tests")
        let controller = ViewTestHost.host(
            DragTestList(songs: songs, library: library).frame(width: 640, height: 600).pinnedItemsStore(store),
            size: CGSize(width: 640, height: 600))
        // The six songs, the library title and its two songs.
        XCTAssertTrue(AppKitTestSupport.pumpRunLoop(until: { Self.table(in: controller.view)?.numberOfRows == 9 }))
        let outline = try XCTUnwrap(Self.table(in: controller.view) as? NSOutlineView)
        let source = try XCTUnwrap(outline.dataSource)

        // Rows of the table, dragged one drag after another: one song, another, three selected
        // songs, a saved song from the library section, and the first song again. What each row
        // hands the table is read the way the drag pasteboard reads it, type by type.
        for rows in [[2], [4], [0, 1, 3], [8], [0]] {
            let writers = rows.compactMap { row in
                outline.item(atRow: row).flatMap { source.outlineView?(outline, pasteboardWriterForItem: $0) }
            }
            XCTAssertEqual(writers.count, rows.count, "rows \(rows) put nothing on the drag")
            let expected = rows.map { $0 < 6 ? "spotify:track:song-\($0 + 1)" : "spotify:track:saved-\($0 - 6)" }
            // The table's drag of these rows offers a song and a pin for each, which is what makes a
            // sidebar playlist light up and take the drop. Before, each row offered only SwiftUI's
            // reorder placeholder.
            for writer in writers {
                let types = Set(writer.writableTypes(for: NSPasteboard(name: .drag)).map(\.rawValue))
                XCTAssertTrue(
                    types.isSuperset(of: [UTType.spotiglassSong.identifier, UTType.spotiglassPinnedItem.identifier]),
                    "rows \(rows) don't offer a song and a pin: \(Self.describe(writer))")
            }
            // macOS 27 hands each row's bytes out when asked; macOS 26 only to a running drag
            // session, so there the types above are what can be checked.
            guard
                ProcessInfo.processInfo.isOperatingSystemAtLeast(
                    OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0))
            else { continue }
            XCTAssertEqual(
                writers.map { Self.dragged(SongDragTransfer.self, as: .spotiglassSong, by: $0)?.uri }, expected,
                "the drag of rows \(rows) doesn't carry their songs: \(writers.map(Self.describe))")
            XCTAssertEqual(
                writers.map {
                    Self.dragged(PinnedItemTransfer.self, as: .spotiglassPinnedItem, by: $0)?.item.spotifyURI
                },
                expected, "dropped anywhere else on the sidebar, they pin")
        }
    }

    /// What a row handed the table, for a failure: what it is and the types it offers.
    private static func describe(_ writer: NSPasteboardWriting) -> String {
        let types = writer.writableTypes(for: NSPasteboard(name: .drag)).map(\.rawValue)
        return "\(type(of: writer)) offering \(types)"
    }

    /// What a dragged row puts on the drag pasteboard for `type`, as the drop decodes it.
    private static func dragged<T: Decodable>(_: T.Type, as type: UTType, by writer: NSPasteboardWriting) -> T? {
        let data = writer.pasteboardPropertyList(forType: NSPasteboard.PasteboardType(type.identifier)) as? Data
        // try?: a row that doesn't carry it reads as nil, which the test reports.
        return data.flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private static func row(_ id: String, position: Int) -> TrackRowViewModel {
        TrackRowViewModel(
            topTrack: MusicTrack(
                id: id, name: "Song \(id)", artists: ["Artist"],
                artistRefs: [MusicArtistRef(id: "ar1", name: "Artist")], albumArtworkURL: nil,
                durationMilliseconds: 180_000, isExplicit: false, isPlayable: true, linkedFromID: nil,
                uri: "spotify:track:\(id)"),
            listPosition: position)
    }

    private static func table(in view: NSView) -> NSTableView? {
        if let table = view as? NSTableView { return table }
        return view.subviews.lazy.compactMap { table(in: $0) }.first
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

/// A playlist's songs as ``PlaylistDetailContent`` lists them, with songs under a title as an
/// artist page's "In your library" (``ArtistDetailView``).
private struct DragTestList: View {
    let songs: [TrackRowViewModel]
    let library: [TrackRowViewModel]
    @State private var selection: Set<String> = []

    var body: some View {
        TrackListView(
            tracks: songs,
            selection: $selection,
            rowBuilder: { TrackListTestRows.row(for: $0) },
            moveRows: { _, _ in nil },
            trailingSection: TrackListTrailingSection(
                header: AnyView(Text(verbatim: "In your library")),
                tracks: library,
                rowBuilder: { TrackListTestRows.row(for: $0) },
                rowContentKey: "library",
                draggableRows: true
            ),
            draggableRows: true
        )
    }
}

/// Adding songs a playlist already has asks once whether to add them anyway or skip them, and the
/// note counts both (#1137). Before, Nightcall dropped on Gym three times went in three times, each
/// drop saying only "Added 1 track to Gym".
@MainActor
final class DuplicatePlaylistAddTests: XCTestCase {
    private let gym = PlaylistBrowsingTestFixtures.playlist(id: "gym", name: "Gym")

    private func makeViewModel(
        listing: [String], playlist: MusicPlaylistSummary? = nil, cache: MusicBrowsingCache = DisabledBrowsingCache()
    ) -> (PlaylistBrowserViewModel, MockBrowsingAPI) {
        let gym = playlist ?? gym
        let api = MockBrowsingAPI(
            playlistResults: [],
            trackResults: [gym.id: [.success(listing.map(PlaylistBrowsingTestFixtures.track(id:)))]])
        let viewModel = PlaylistBrowserViewModel(api: api, cache: cache)
        viewModel.currentUserID = gym.ownerID
        viewModel.playlistsByID = [gym.id: gym]
        viewModel.playlistState = .loaded([PlaylistRowViewModel(gym)])
        return (viewModel, api)
    }

    /// Drops `ids` on Gym and answers the question with `choice` once it shows.
    private func drop(
        _ ids: [String], on viewModel: PlaylistBrowserViewModel, answering choice: PendingDuplicateAdd.Choice
    ) async throws -> PendingDuplicateAdd {
        let songs = ids.map { SongDragTransfer(uri: "spotify:track:\($0)") }
        let gym = gym
        let adding = Task { await viewModel.addDroppedSongs(songs, playlistID: gym.id, playlistName: gym.name) }
        await waitUntil("the question", changes: viewModel.$pendingDuplicateAdd) {
            viewModel.pendingDuplicateAdd != nil
        }
        let question = try XCTUnwrap(viewModel.pendingDuplicateAdd)
        viewModel.answerDuplicateAdd(question, choice)
        await adding.value
        return question
    }

    func testDroppingASongThePlaylistHasAsksAndSkipLeavesItOut() async throws {
        let (viewModel, api) = makeViewModel(listing: ["nightcall", "a"])

        let question = try await drop(["nightcall", "b"], on: viewModel, answering: .skip)

        XCTAssertEqual(question.duplicateCount, 1)
        XCTAssertEqual(question.totalCount, 2)
        XCTAssertEqual(api.addTracksCalls.map(\.uris), [["spotify:track:b"]])
        XCTAssertEqual(viewModel.trackMutationToast?.text, "Added 1 track to Gym. Skipped 1 already in it.")
        XCTAssertNil(viewModel.pendingDuplicateAdd)
    }

    func testAddAnywayAddsEverySongAndSaysWhichWereThere() async throws {
        let (viewModel, api) = makeViewModel(listing: ["nightcall"])

        _ = try await drop(["nightcall", "b"], on: viewModel, answering: .addAnyway)

        XCTAssertEqual(api.addTracksCalls.map(\.uris), [["spotify:track:nightcall", "spotify:track:b"]])
        XCTAssertEqual(viewModel.trackMutationToast?.text, "Added 2 tracks to Gym. 1 was already in it.")
    }

    /// The third drop of Nightcall on Gym: skipped, nothing goes in, and the note says so.
    func testSkippingWhenEverySongIsThereAddsNothing() async throws {
        let (viewModel, api) = makeViewModel(listing: ["nightcall", "nightcall"])

        let question = try await drop(["nightcall"], on: viewModel, answering: .skip)

        XCTAssertEqual(question.duplicateCount, question.totalCount)
        XCTAssertTrue(api.addTracksCalls.isEmpty)
        XCTAssertEqual(viewModel.trackMutationToast?.text, "Skipped 1 track already in Gym")
    }

    /// Songs the playlist doesn't have go in at once, as before.
    func testNewSongsGoInWithoutAQuestion() async {
        let (viewModel, api) = makeViewModel(listing: ["nightcall"])

        await viewModel.addDroppedSongs(
            [SongDragTransfer(uri: "spotify:track:b")], playlistID: gym.id, playlistName: gym.name)

        XCTAssertNil(viewModel.pendingDuplicateAdd)
        XCTAssertEqual(api.addTracksCalls.map(\.uris), [["spotify:track:b"]])
        XCTAssertEqual(viewModel.trackMutationToast?.text, "Added 1 track to Gym")
    }

    /// Add to Playlist asks the same, and a playlist that lists the song under another ID (Apple
    /// Music: its library ID, where the row being added has the catalog one) counts as having it.
    func testAddToPlaylistAsksForASongListedUnderItsOtherID() async throws {
        let (viewModel, api) = makeViewModel(listing: ["i.library-nightcall"])
        api.otherSavedTrackIDs = ["nightcall": ["i.library-nightcall"]]
        let rows = TrackRowViewModel.numberedPlaylistRows([PlaylistBrowsingTestFixtures.track(id: "nightcall")])
        let gym = gym

        let adding = Task { await viewModel.addRowsToPlaylist(rows, playlistID: gym.id, playlistName: gym.name) }
        await waitUntil("the question", changes: viewModel.$pendingDuplicateAdd) {
            viewModel.pendingDuplicateAdd != nil
        }
        let question = try XCTUnwrap(viewModel.pendingDuplicateAdd)
        XCTAssertEqual(question.duplicateCount, 1)
        viewModel.answerDuplicateAdd(question, .skip)
        await adding.value

        XCTAssertTrue(api.addTracksCalls.isEmpty)
    }

    /// A question nobody answers, such as one dropped when the service changes, adds nothing.
    func testAQuestionDroppedUnansweredAddsNothing() async throws {
        let (viewModel, api) = makeViewModel(listing: ["nightcall"])
        let gym = gym
        let adding = Task {
            await viewModel.addDroppedSongs(
                [SongDragTransfer(uri: "spotify:track:nightcall")], playlistID: gym.id, playlistName: gym.name)
        }
        await waitUntil("the question", changes: viewModel.$pendingDuplicateAdd) {
            viewModel.pendingDuplicateAdd != nil
        }
        viewModel.pendingDuplicateAdd = nil
        await adding.value

        XCTAssertTrue(api.addTracksCalls.isEmpty)
        XCTAssertNil(viewModel.trackMutationToast, "the note that the add arrived goes when it adds nothing")
    }

    /// Gym's rows aren't saved, so they come from the service, which can take a while for a long
    /// playlist: a note says at once that the drop arrived, and the question takes over from it.
    func testADropThatReadsThePlaylistSaysAtOnceThatItArrived() async throws {
        let (viewModel, _) = makeViewModel(listing: ["nightcall"])
        var notes: [String?] = []
        let watching = viewModel.$trackMutationToast.sink { notes.append($0?.text) }
        defer { watching.cancel() }
        let gym = gym
        let adding = Task {
            await viewModel.addDroppedSongs(
                [SongDragTransfer(uri: "spotify:track:nightcall"), SongDragTransfer(uri: "spotify:track:b")],
                playlistID: gym.id, playlistName: gym.name)
        }
        await waitUntil("the question", changes: viewModel.$pendingDuplicateAdd) {
            viewModel.pendingDuplicateAdd != nil
        }

        XCTAssertEqual(notes, [nil, "Adding 2 tracks to Gym…", nil])

        viewModel.answerDuplicateAdd(try XCTUnwrap(viewModel.pendingDuplicateAdd), .skip)
        await adding.value
        XCTAssertEqual(viewModel.trackMutationToast?.text, "Added 1 track to Gym. Skipped 1 already in it.")
    }

    /// The read of Gym keeps the songs being added: on Apple Music a long playlist's read could
    /// otherwise push them out of what the app remembers, and the add would fail.
    func testTheReadKeepsTheSongsBeingAdded() async {
        let (viewModel, api) = makeViewModel(listing: ["a"])

        await viewModel.addDroppedSongs(
            [SongDragTransfer(uri: "spotify:track:b")], playlistID: gym.id, playlistName: gym.name)

        XCTAssertEqual(api.keptSongs, [["spotify:track:b"]])
        XCTAssertEqual(api.addTracksCalls.map(\.uris), [["spotify:track:b"]])
    }

    /// A song the playlist lists under another ID than the one being added (Apple Music: a library
    /// playlist's persistent ID, where Add to Playlist from search has the catalog ID) counts as
    /// there when the read says the song goes by both.
    func testASongTheReadKnowsUnderAnotherIDAsks() async throws {
        let (viewModel, api) = makeViewModel(listing: ["-17"])
        api.otherIDsOfListedSongs = ["-17", "nightcall"]

        let question = try await drop(["nightcall"], on: viewModel, answering: .skip)

        XCTAssertEqual(question.duplicateCount, 1)
        XCTAssertTrue(api.addTracksCalls.isEmpty)
    }

    /// Spotify's saved rows of Gym match the snapshot the sidebar knows, but Nightcall was added on
    /// my phone since: the check reads Gym from the service instead of trusting them.
    func testSavedSpotifyRowsDontHideASongAddedElsewhere() async throws {
        let gym = PlaylistBrowsingTestFixtures.playlist(id: "gym", name: "Gym", snapshotID: "before-the-phone")
        let cache = MockBrowsingCache(
            cachedPlaylists: [gym], cachedTracks: [gym.id: [PlaylistBrowsingTestFixtures.track(id: "a")]])
        let (viewModel, api) = makeViewModel(listing: ["a", "nightcall"], playlist: gym, cache: cache)
        api.currentSnapshotIDs = [gym.id: "after-the-phone"]

        let question = try await drop(["nightcall"], on: viewModel, answering: .skip)

        XCTAssertEqual(question.duplicateCount, 1)
        XCTAssertTrue(api.addTracksCalls.isEmpty)
    }

    /// Gym hasn't changed since its rows were saved (its snapshot on Spotify is the saved one):
    /// the check uses them and asks without reading the whole playlist again.
    func testUnchangedSavedSpotifyRowsAnswerWithoutAWholeRead() async throws {
        let gym = PlaylistBrowsingTestFixtures.playlist(id: "gym", name: "Gym", snapshotID: "unchanged")
        let cache = MockBrowsingCache(
            cachedPlaylists: [gym],
            cachedTracks: [gym.id: ["a", "nightcall"].map(PlaylistBrowsingTestFixtures.track(id:))])
        let (viewModel, api) = makeViewModel(listing: ["a", "nightcall"], playlist: gym, cache: cache)
        api.currentSnapshotIDs = [gym.id: "unchanged"]

        let question = try await drop(["nightcall"], on: viewModel, answering: .skip)

        XCTAssertEqual(question.duplicateCount, 1)
        XCTAssertNil(api.playlistTracksInvocationCountByID[gym.id], "no whole read")
    }

    /// Gym on Spotify, with 2,000 songs and nothing saved, read once per whole read with
    /// `reads` (each read's songs), at snapshot "before".
    private func makeLongSpotifyGym(reads: [[String]]) -> (PlaylistBrowserViewModel, MockBrowsingAPI) {
        let gym = gym
        let api = MockBrowsingAPI(
            playlistResults: [],
            trackResults: [gym.id: reads.map { .success($0.map(PlaylistBrowsingTestFixtures.track(id:))) }])
        let viewModel = PlaylistBrowserViewModel(api: api, cache: DisabledBrowsingCache())
        viewModel.currentUserID = gym.ownerID
        viewModel.playlistsByID = [gym.id: gym]
        viewModel.playlistState = .loaded([PlaylistRowViewModel(gym)])
        api.currentSnapshotIDs = [gym.id: "before"]
        return (viewModel, api)
    }

    private static let twoThousandSongs = (0..<2_000).map { "song\($0)" }

    /// The case in #1175: two drops in a row on a 2,000-song Spotify playlist. The second costs one
    /// snapshot request, not a second whole read, and a song the first drop put in still asks.
    func testASecondDropOnTheSameSpotifyPlaylistDoesntReadItAgain() async throws {
        let (viewModel, api) = makeLongSpotifyGym(reads: [Self.twoThousandSongs, Self.twoThousandSongs])
        api.snapshotsAfterAdds = ["after-first", "after-second"]

        await viewModel.addDroppedSongs(
            [SongDragTransfer(uri: "spotify:track:nightcall")], playlistID: gym.id, playlistName: gym.name)
        await viewModel.addDroppedSongs(
            [SongDragTransfer(uri: "spotify:track:b")], playlistID: gym.id, playlistName: gym.name)

        XCTAssertEqual(api.addTracksCalls.map(\.uris), [["spotify:track:nightcall"], ["spotify:track:b"]])
        XCTAssertEqual(api.playlistTracksInvocationCountByID[gym.id], 1, "only the first drop reads Gym")
        // The first drop asks before and after its read, the second only once.
        XCTAssertEqual(api.currentSnapshotIDRequests, [gym.id, gym.id, gym.id])

        // Nightcall went in with the first drop: dropping it again asks, still without a read.
        let question = try await drop(["nightcall", "song5", "c"], on: viewModel, answering: .skip)

        XCTAssertEqual(question.duplicateCount, 2)
        XCTAssertEqual(api.addTracksCalls.last?.uris, ["spotify:track:c"])
        XCTAssertEqual(api.playlistTracksInvocationCountByID[gym.id], 1, "no second whole read")
    }

    /// Nightcall was added to Gym on my phone between two drops: Gym's snapshot on Spotify is no
    /// longer the one my first drop returned, so the second drop reads Gym fresh and asks.
    func testADropAfterGymChangedOnAnotherDeviceReadsItFresh() async throws {
        let (viewModel, api) = makeLongSpotifyGym(reads: [
            Self.twoThousandSongs, Self.twoThousandSongs + ["b", "nightcall"],
        ])
        api.snapshotsAfterAdds = ["after-first"]

        await viewModel.addDroppedSongs(
            [SongDragTransfer(uri: "spotify:track:b")], playlistID: gym.id, playlistName: gym.name)
        api.currentSnapshotIDs = [gym.id: "after-the-phone"]
        let question = try await drop(["nightcall"], on: viewModel, answering: .skip)

        XCTAssertEqual(question.duplicateCount, 1)
        XCTAssertEqual(api.playlistTracksInvocationCountByID[gym.id], 2, "read fresh")
        XCTAssertEqual(api.addTracksCalls.map(\.uris), [["spotify:track:b"]])
    }

    /// Nightcall was added to Gym on my phone while my first drop was still reading it: what that
    /// read saw no longer holds, so the second drop reads Gym fresh and asks.
    func testAChangeDuringTheReadMakesTheNextDropReadFresh() async throws {
        let (viewModel, api) = makeLongSpotifyGym(reads: [
            Self.twoThousandSongs, Self.twoThousandSongs + ["nightcall", "b"],
        ])
        api.snapshotsAfterAdds = ["after-first"]
        let gym = gym
        api.onPlaylistTracksInvocation = { [weak api] _ in
            api?.onPlaylistTracksInvocation = nil
            api?.currentSnapshotIDs = [gym.id: "after-the-phone"]
        }

        await viewModel.addDroppedSongs(
            [SongDragTransfer(uri: "spotify:track:b")], playlistID: gym.id, playlistName: gym.name)
        let question = try await drop(["nightcall"], on: viewModel, answering: .skip)

        XCTAssertEqual(question.duplicateCount, 1)
        XCTAssertEqual(api.playlistTracksInvocationCountByID[gym.id], 2, "read fresh")
        XCTAssertEqual(api.addTracksCalls.map(\.uris), [["spotify:track:b"]])
    }

    /// Nightcall was added on my phone while the question about the first drop was showing: the
    /// songs that drop read no longer hold, so the next drop reads Gym fresh.
    func testAChangeWhileTheQuestionShowsMakesTheNextDropReadFresh() async throws {
        let (viewModel, api) = makeLongSpotifyGym(reads: [["a"], ["a", "nightcall", "b"]])
        api.snapshotsAfterAdds = ["after-first"]
        let gym = gym
        let adding = Task {
            await viewModel.addDroppedSongs(
                ["a", "b"].map { SongDragTransfer(uri: "spotify:track:\($0)") }, playlistID: gym.id,
                playlistName: gym.name)
        }
        await waitUntil("the question", changes: viewModel.$pendingDuplicateAdd) {
            viewModel.pendingDuplicateAdd != nil
        }
        api.currentSnapshotIDs = [gym.id: "after-the-phone"]
        viewModel.answerDuplicateAdd(try XCTUnwrap(viewModel.pendingDuplicateAdd), .skip)
        await adding.value
        XCTAssertEqual(api.addTracksCalls.map(\.uris), [["spotify:track:b"]])

        let question = try await drop(["nightcall"], on: viewModel, answering: .skip)

        XCTAssertEqual(question.duplicateCount, 1)
        XCTAssertEqual(api.playlistTracksInvocationCountByID[gym.id], 2, "read fresh")
    }

    /// A playlist past Spotify's 10,000 songs (an Apple Music one can be): a song at the very end
    /// still asks.
    func testASongPastTenThousandRowsStillAsks() async throws {
        let (viewModel, api) = makeViewModel(listing: (0..<10_000).map { "song\($0)" } + ["nightcall"])

        let question = try await drop(["nightcall"], on: viewModel, answering: .skip)

        XCTAssertEqual(question.duplicateCount, 1)
        XCTAssertTrue(api.addTracksCalls.isEmpty)
    }

    /// Apple Music's playlists carry one stand-in snapshot that never changes, so saved rows can't
    /// tell that Nightcall was added in the Music app since: the check reads the playlist again.
    func testAnAppleMusicPlaylistIsReadAgainRatherThanTrustingSavedRows() async throws {
        let gym = PlaylistBrowsingTestFixtures.playlist(
            id: "gym", name: "Gym", snapshotID: AppleMusicItemMapping.playlistSnapshotID)
        let cache = MockBrowsingCache(
            cachedPlaylists: [gym], cachedTracks: [gym.id: [PlaylistBrowsingTestFixtures.track(id: "a")]])
        let (viewModel, api) = makeViewModel(listing: ["a", "nightcall"], playlist: gym, cache: cache)
        let adding = Task {
            await viewModel.addDroppedSongs(
                [SongDragTransfer(uri: "spotify:track:nightcall")], playlistID: gym.id, playlistName: gym.name)
        }
        await waitUntil("the question", changes: viewModel.$pendingDuplicateAdd) {
            viewModel.pendingDuplicateAdd != nil
        }

        viewModel.answerDuplicateAdd(try XCTUnwrap(viewModel.pendingDuplicateAdd), .skip)
        await adding.value
        XCTAssertTrue(api.addTracksCalls.isEmpty)
    }

    /// Signing out while Gym is read: the add belonged to the old account, so no question shows
    /// and nothing is sent.
    func testSigningOutDuringTheReadAddsNothing() async {
        let (viewModel, api) = makeViewModel(listing: ["nightcall"])
        let readHeld = AsyncSignal()
        api.playlistTracksHold = readHeld
        let reading = AsyncSignal()
        api.onPlaylistTracksInvocation = { _ in reading.signal() }
        let gym = gym
        let adding = Task {
            await viewModel.addDroppedSongs(
                [SongDragTransfer(uri: "spotify:track:nightcall")], playlistID: gym.id, playlistName: gym.name)
        }
        await reading.wait()

        viewModel.clearForSignOut()
        readHeld.signal()
        await adding.value

        XCTAssertNil(viewModel.pendingDuplicateAdd)
        XCTAssertTrue(api.addTracksCalls.isEmpty)
        XCTAssertNil(viewModel.trackMutationToast)
    }

    /// Signing out right after Add Anyway, while Gym's snapshot is asked again: the answer was for
    /// the old account, so nothing is sent.
    func testSigningOutAfterTheAnswerWhileTheSnapshotIsAskedAddsNothing() async throws {
        let (viewModel, api) = makeViewModel(listing: ["nightcall"])
        api.currentSnapshotIDs = [gym.id: "before"]
        let gym = gym
        let adding = Task {
            await viewModel.addDroppedSongs(
                [SongDragTransfer(uri: "spotify:track:nightcall")], playlistID: gym.id, playlistName: gym.name)
        }
        await waitUntil("the question", changes: viewModel.$pendingDuplicateAdd) {
            viewModel.pendingDuplicateAdd != nil
        }
        let asking = AsyncSignal()
        let answerHeld = AsyncSignal()
        api.onCurrentSnapshotIDRequest = { _ in
            asking.signal()
            await answerHeld.wait()
        }

        viewModel.answerDuplicateAdd(try XCTUnwrap(viewModel.pendingDuplicateAdd), .addAnyway)
        await asking.wait()
        viewModel.clearForSignOut()
        answerHeld.signal()
        await adding.value

        XCTAssertTrue(api.addTracksCalls.isEmpty)
    }
}
