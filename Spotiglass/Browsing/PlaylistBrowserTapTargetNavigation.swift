import Foundation

/// Tap-target navigation helpers extracted from ``PlaylistBrowserView`` for unit testing.
enum PlaylistBrowserTapTargetNavigation {
    static func openArtist(
        _ target: ArtistTapTarget,
        origin: BrowserNavigationOrigin,
        selectArtist: @MainActor (String, BrowserNavigationOrigin, String?) async -> Void,
        resolveArtistID: (String) async throws -> String?,
        showFailure: @MainActor (DisplayError) -> Void
    ) async {
        if let id = target.id {
            await selectArtist(id, origin, target.name)
            return
        }
        do {
            guard let resolvedID = try await resolveArtistID(target.name) else { return }
            await selectArtist(resolvedID, origin, target.name)
        } catch {
            await logFailure(error, opening: target.name, showFailure: showFailure)
        }
    }

    static func openAlbum(
        _ album: AlbumTapTarget,
        artistSubtitle: String,
        artworkURL: URL?,
        origin: BrowserNavigationOrigin,
        selectAlbum: @MainActor (String, String, String, URL?, BrowserNavigationOrigin) async -> Void,
        resolveAlbumID: (String, String) async throws -> String?,
        showFailure: @MainActor (DisplayError) -> Void
    ) async {
        if let id = album.id {
            await selectAlbum(id, album.name, artistSubtitle, artworkURL, origin)
            return
        }
        do {
            guard let resolvedID = try await resolveAlbumID(album.name, artistSubtitle) else { return }
            await selectAlbum(resolvedID, album.name, artistSubtitle, artworkURL, origin)
        } catch {
            await logFailure(error, opening: album.name, showFailure: showFailure)
        }
    }

    /// The artist of the song's own artists `target` names (#1049): the one called that, else the
    /// one a credit like "Bad Bunny & RaiNao" names first. `target` itself, to be looked up by
    /// name, when the song named none of them.
    static func songArtist(_ target: ArtistTapTarget, in links: MusicSongLinks) -> ArtistTapTarget {
        let fold = { (name: String) in
            name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        }
        let wanted = fold(target.name)
        if let exact = links.artists.first(where: { fold($0.name) == wanted }) {
            return ArtistTapTarget(id: exact.id, name: exact.name)
        }
        let named = links.artists.compactMap { artist -> (artist: MusicArtistRef, at: String.Index)? in
            let name = fold(artist.name)
            guard !name.isEmpty, let range = wanted.range(of: name) else { return nil }
            return (artist, range.lowerBound)
        }
        guard let first = named.min(by: { $0.at < $1.at })?.artist else { return target }
        return ArtistTapTarget(id: first.id, name: first.name)
    }

    /// A lookup that failed used to leave the tap doing nothing at all (#595): now it says so.
    /// A cancelled one (another tap, the window closing) stays quiet.
    private static func logFailure(
        _ error: Error,
        opening name: String,
        showFailure: @MainActor (DisplayError) -> Void
    ) async {
        guard !(error is CancellationError), !Task.isCancelled else { return }
        await showFailure(
            ErrorReporting.report(
                error,
                while: "looking up a name to open it",
                in: .browsing,
                context: [.private("name", name)],
                showing: ErrorMessage(message: SpotiglassL10n.format("browser.tapTarget.openFailed", name))
            ))
    }
}
