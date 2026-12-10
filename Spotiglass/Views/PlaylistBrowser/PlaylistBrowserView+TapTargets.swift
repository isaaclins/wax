import SwiftUI

extension PlaylistBrowserView {
    /// Artist and album links in the player bar and the queue stay usable next to the lyrics.
    /// Following one closes the lyrics first, even when it leads to the page already under
    /// them (#438).
    func openArtistFromTapTarget(_ target: ArtistTapTarget, origin: BrowserNavigationOrigin = .extend) {
        lyricsOverlay.dismiss()
        Task {
            await PlaylistBrowserTapTargetNavigation.openArtist(
                target,
                origin: origin,
                selectArtist: { id, origin, displayName in
                    await viewModel.selectArtist(id: id, origin: origin, displayName: displayName)
                },
                resolveArtistID: { name in
                    try await resolveArtistID(forName: name)
                },
                showFailure: { viewModel.trackMutationToast = .failed($0) }
            )
        }
    }

    func openAlbumFromTapTarget(
        _ album: AlbumTapTarget,
        artistSubtitle: String,
        artworkURL: URL?,
        origin: BrowserNavigationOrigin = .extend
    ) {
        lyricsOverlay.dismiss()
        Task {
            await PlaylistBrowserTapTargetNavigation.openAlbum(
                album,
                artistSubtitle: artistSubtitle,
                artworkURL: artworkURL,
                origin: origin,
                selectAlbum: { id, title, subtitle, artwork, origin in
                    await viewModel.selectAlbum(
                        id: id,
                        displayTitle: title,
                        displaySubtitle: subtitle,
                        artworkURL: artwork,
                        origin: origin
                    )
                },
                resolveAlbumID: { name, hint in
                    try await resolveAlbumID(name: name, artistHint: hint)
                },
                showFailure: { viewModel.trackMutationToast = .failed($0) }
            )
        }
    }

    /// Go to Artist and Go to Album in every song menu (#1049). The same navigation on every
    /// redraw of this browser, so a redraw doesn't run the song rows that read it (#1094).
    var songNavigation: SongNavigation {
        SongNavigation(
            owner: ObjectIdentifier(viewModel),
            openArtist: { target, song in openArtistFromSong(target, song: song) },
            openAlbum: { album, song in openAlbumFromSong(album, song: song) },
            knownCreditArtists: { [viewModel] row in viewModel.knownCreditArtists(for: row) },
            readCreditArtists: { row in
                await viewModel.creditArtists(for: row) { name in try await resolveArtistID(forName: name) }
            }
        )
    }

    /// An artist a song menu named without an ID is looked up on the song itself first, which
    /// knows exactly who it is (#1049), and by name only when the song can't say.
    func openArtistFromSong(_ target: ArtistTapTarget, song: TrackRowViewModel) {
        guard target.id == nil, let uri = MusicPlayableURI.canonical(song.playableURI) else {
            openArtistFromTapTarget(target)
            return
        }
        Task {
            let links = await viewModel.songLinks(for: uri)
            openArtistFromTapTarget(PlaylistBrowserTapTargetNavigation.songArtist(target, in: links))
        }
    }

    /// The song's album, looked up on the song itself when it was listed by title only (#1049).
    func openAlbumFromSong(_ album: AlbumTapTarget, song: TrackRowViewModel) {
        guard album.id == nil, let uri = MusicPlayableURI.canonical(song.playableURI) else {
            openAlbumFromTapTarget(album, artistSubtitle: song.subtitle, artworkURL: song.artworkURL)
            return
        }
        Task {
            let links = await viewModel.songLinks(for: uri)
            let read = links.album.flatMap { $0.id == nil ? nil : $0 }
            openAlbumFromTapTarget(
                read.map { AlbumTapTarget(id: $0.id, name: album.name.isEmpty ? $0.name : album.name) } ?? album,
                artistSubtitle: song.subtitle,
                artworkURL: song.artworkURL
            )
        }
    }

    func resolveAlbumID(name: String, artistHint: String) async throws -> String? {
        try await PlaylistBrowserTapTargetResolver.resolveAlbumID(name: name, artistHint: artistHint) { query, limit in
            try await catalogProvider.search(query: query, limit: limit)
        }
    }

    func resolveArtistID(forName name: String) async throws -> String? {
        try await PlaylistBrowserTapTargetResolver.resolveArtistID(forName: name) { query, limit in
            try await catalogProvider.search(query: query, limit: limit)
        }
    }
}
