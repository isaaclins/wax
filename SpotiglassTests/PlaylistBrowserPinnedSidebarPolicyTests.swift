import XCTest

@testable import Spotiglass

@MainActor
final class PlaylistBrowserPinnedSidebarPolicyTests: XCTestCase {
    private var settings: SpotiglassSettingsStore!

    override func setUpWithError() throws {
        try super.setUpWithError()
        settings = try ViewTestHost.makeSettingsStore()
        SpotiglassL10n.settingsStore = settings
    }

    override func tearDown() {
        SpotiglassL10n.settingsStore = nil
        settings = nil
        super.tearDown()
    }

    /// Clicks a pinned album whose page fails with `failure`, coming from Home, and returns whether
    /// the pin was marked unavailable and which row is selected afterwards.
    private func clickPinnedAlbum(
        failingWith failure: any Error
    ) async throws -> (isMarkedGone: Bool, selection: SidebarSelection?) {
        let browser = PlaylistBrowserViewModel(
            api: MockBrowsingAPI(
                playlistResults: [.success([])], trackResults: [:], albumTracksHandler: { _, _, _ in throw failure }),
            cache: MockBrowsingCache())
        let pin = PinnedItem(
            id: PinnedItem.id(forKind: .album, spotifyID: "a1"), kind: .album, title: "Album", subtitle: "Artist",
            artworkURL: nil, spotifyURI: "spotify:album:a1", isStale: false)
        var marked: Bool?
        var selection: SidebarSelection? = .pinnedItem(pin.id)
        await PlaylistBrowserSidebarSelectionHandling.activatePinnedItem(
            pin,
            previousSelection: .home,
            lastNonPinnedSelection: .home,
            callbacks: .init(
                setSidebarSelection: { selection = $0 },
                goBackToPageRow: { XCTFail("the album opens a page of its own") },
                selectSidebarPlaylist: { _ in },
                selectArtist: { _, _, _ in },
                selectAlbum: { id, title, subtitle, artwork, origin in
                    await browser.selectAlbum(
                        id: id, displayTitle: title, displaySubtitle: subtitle, artworkURL: artwork, origin: origin)
                },
                playURI: { _ in },
                markStale: { _, isStale in marked = isStale },
                detailState: { browser.detailState }))
        guard case .error = browser.detailState else {
            XCTFail("the album's page is \(browser.detailState)")
            return (false, nil)
        }
        return (try XCTUnwrap(marked), selection)
    }

    /// The pin was marked only in English: the check read the error's words, which are translated (#1376).
    func testAPinnedAlbumThatIsGoneIsMarkedInEveryLanguage() async throws {
        let failures: [any Error] = [
            SpotifyAPIError.notFound(message: nil),
            SpotifyAPIError.notFound(message: "Resource missing"),
            SpotifyAPIError.forbidden(message: "Forbidden", details: nil),
            AppleMusicBrowsingError.notFound,
        ]
        for language in AppLanguage.allCases {
            try settings.mutate { $0.appearance.language = language }
            for failure in failures {
                let result = try await clickPinnedAlbum(failingWith: failure)
                XCTAssertTrue(result.isMarkedGone, "\(language): \(failure)")
                XCTAssertEqual(result.selection, .home, "\(language): \(failure)")
            }
        }
    }

    func testAPinnedAlbumThatFailedForNowIsNotMarkedInAnyLanguage() async throws {
        let failures: [any Error] = [
            SpotifyAPIError.network("offline"),
            SpotifyAPIError.rateLimited(retryAfter: 30),
            // Spotify's own words don't decide it either.
            SpotifyAPIError.server(statusCode: 503, message: "This is no longer available", details: nil),
            SpotifyAPIError.unauthorized,
            URLError(.notConnectedToInternet),
        ]
        for language in AppLanguage.allCases {
            try settings.mutate { $0.appearance.language = language }
            for failure in failures {
                let result = try await clickPinnedAlbum(failingWith: failure)
                XCTAssertFalse(result.isMarkedGone, "\(language): \(failure)")
                XCTAssertNotEqual(result.selection, .home, "\(language): \(failure)")
            }
        }
    }

    /// A playlist that left the library has no error of its own: the page says it is gone.
    func testAPlaylistMissingFromTheLibraryIsGoneInEveryLanguage() async throws {
        for language in AppLanguage.allCases {
            try settings.mutate { $0.appearance.language = language }
            let browser = PlaylistBrowserViewModel(
                api: MockBrowsingAPI(playlistResults: [.success([])], trackResults: [:]), cache: MockBrowsingCache())
            await browser.loadTracks(for: "missing", refreshCachedData: false, session: browser.detailSession)
            XCTAssertTrue(
                PlaylistBrowserPinnedSidebarPolicy.itemShouldBeMarkedStale(for: browser.detailState), "\(language)")
        }
    }

    func testItemShouldBeMarkedStaleForErrorAndStaleCache() {
        let gone = DisplayError.reported(
            PlaylistBrowserViewModel.displayError(for: SpotifyAPIError.notFound(message: nil)))
        let cachedDetail = BrowsingDetailContent.playlist(
            PlaylistDetailViewModel(
                playlist: PlaylistRowViewModel(
                    MusicPlaylistSummary(
                        id: "p", name: "P",
                        ownerID: "test-owner", ownerName: "O",
                        imageURL: nil, trackCount: 0, snapshotID: "s"
                    )
                ),
                tracks: []
            ))
        XCTAssertTrue(PlaylistBrowserPinnedSidebarPolicy.itemShouldBeMarkedStale(for: .staleCache(cachedDetail, gone)))
        XCTAssertFalse(PlaylistBrowserPinnedSidebarPolicy.itemShouldBeMarkedStale(for: .staleCache(cachedDetail, nil)))
        XCTAssertFalse(PlaylistBrowserPinnedSidebarPolicy.itemShouldBeMarkedStale(for: .loading))
    }
}
