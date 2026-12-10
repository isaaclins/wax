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
            return exact
        }
        let named = links.artists.compactMap { artist -> (artist: ArtistTapTarget, at: String.Index)? in
            wordRange(of: fold(artist.name), in: wanted).map { (artist, $0.lowerBound) }
        }
        return named.min(by: { $0.at < $1.at })?.artist ?? target
    }

    /// Where `name` stands in `credit` as whole words: an artist called "A" isn't named by "Bad
    /// Bunny & RaiNao".
    private static func wordRange(of name: String, in credit: String) -> Range<String.Index>? {
        guard !name.isEmpty else { return nil }
        let isInWord = { (character: Character?) in character.map { $0.isLetter || $0.isNumber } ?? false }
        var from = credit.startIndex
        while let range = credit.range(of: name, range: from..<credit.endIndex) {
            let before = range.lowerBound == credit.startIndex ? nil : credit[credit.index(before: range.lowerBound)]
            let after = range.upperBound == credit.endIndex ? nil : credit[range.upperBound]
            if !isInWord(before), !isInWord(after) { return range }
            from = credit.index(after: range.lowerBound)
        }
        return nil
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
