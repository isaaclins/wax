import XCTest

@testable import Spotiglass

@MainActor
final class QueueViewModelCoreTests: XCTestCase {
    func testIsPlaybackPlayingReflectsSessionState() {
        let api = MockPlaybackAPI()
        let playback = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: api, webCommander: MockWebPlaybackCommander()))
        let queue = QueueViewModel(provider: SpotifyPlaybackProvider(playbackAPI: api), playbackSession: playback)
        XCTAssertFalse(queue.isPlaybackPlaying)

        playback.setConnectionState(
            .playing(
                PlaybackNowPlaying(
                    name: "T",
                    artists: [],
                    albumName: nil,
                    albumID: nil,
                    albumArtURL: nil,
                    durationMilliseconds: 1,
                    positionMilliseconds: 0,
                    uri: "spotify:track:1"
                )))
        XCTAssertTrue(queue.isPlaybackPlaying)
    }

    func testHandleSdkQueueSnapshotChangeRefreshesWhenPanelVisible() async {
        let api = MockPlaybackAPI()
        let fetchQueueStarted = AsyncSignal()
        api.onFetchQueue = {
            fetchQueueStarted.signal()
        }
        let playback = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: api, webCommander: MockWebPlaybackCommander()))
        let queue = QueueViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: api), playbackSession: playback,
            pollIntervalNanoseconds: 60_000_000_000)
        playback.setConnectionState(
            .playing(
                PlaybackNowPlaying(
                    name: "T",
                    artists: [],
                    albumName: nil,
                    albumID: nil,
                    albumArtURL: nil,
                    durationMilliseconds: 1,
                    positionMilliseconds: 0,
                    uri: "spotify:track:1"
                )))
        queue.setPanelVisible(true)
        queue.handleSdkQueueSnapshotChanged()
        // visible queue updates should fetch the REST queue
        await fetchQueueStarted.wait()
        XCTAssertTrue(api.actions.contains("fetchQueue"))
    }

    func testHandleSdkQueueSnapshotChangeNoOpsWhenPanelHidden() async {
        let api = MockPlaybackAPI()
        let playback = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: api, webCommander: MockWebPlaybackCommander()))
        let queue = QueueViewModel(provider: SpotifyPlaybackProvider(playbackAPI: api), playbackSession: playback)
        // Only a playing or paused song makes the handler read the queue at all.
        playback.setConnectionState(
            .playing(
                PlaybackNowPlaying(
                    name: "T",
                    artists: [],
                    albumName: nil,
                    albumID: nil,
                    albumArtURL: nil,
                    durationMilliseconds: 1,
                    positionMilliseconds: 0,
                    uri: "spotify:track:1"
                )))
        queue.setPanelVisible(false)
        queue.handleSdkQueueSnapshotChanged()
        await AppKitTestSupport.settle()
        XCTAssertFalse(api.actions.contains("fetchQueue"))
        XCTAssertNil(queue.pollTask)
    }

    func testSetAppActiveNoOpsWhenUnchanged() {
        let api = MockPlaybackAPI()
        let playback = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: api, webCommander: MockWebPlaybackCommander()))
        let queue = QueueViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: api), playbackSession: playback,
            pollIntervalNanoseconds: 60_000_000_000)
        playback.setConnectionState(
            .playing(
                PlaybackNowPlaying(
                    name: "T",
                    artists: [],
                    albumName: nil,
                    albumID: nil,
                    albumArtURL: nil,
                    durationMilliseconds: 1,
                    positionMilliseconds: 0,
                    uri: "spotify:track:1"
                )))
        queue.isPanelVisible = true
        queue.restartPollingIfNeeded()
        let pollTask = queue.pollTask
        XCTAssertNotNil(pollTask)
        queue.setAppActive(true)
        XCTAssertEqual(queue.pollTask, pollTask, "the app was already active, so the running poll goes on")
        queue.setAppActive(false)
        XCTAssertNil(queue.pollTask)
    }

    func testQueueItemDurationLabelUsesFormatter() {
        let item = QueueItem(
            name: "T",
            subtitle: "S",
            albumArtURL: nil,
            durationMilliseconds: 125_000,
            uri: "spotify:track:1"
        )
        XCTAssertEqual(item.durationLabel, TrackDuration.text(seconds: 125))
    }
}

/// #785: the queue banner hid a cancelled request only when its message held the English word
/// "cancelled", so with the app in German or Spanish a cancelled Spotify request could show
/// "Queue update failed". A cancellation is recognised by its type or code now.
@MainActor
final class QueueCancelledRequestBannerTests: XCTestCase {
    private func withAppLanguage(_ language: AppLanguage, _ body: () async throws -> Void) async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("queue-cancelled-\(UUID().uuidString).json")
        let store = SpotiglassSettingsStore(fileURL: url)
        try store.mutate { $0.appearance.language = language }
        SpotiglassL10n.settingsStore = store
        defer {
            SpotiglassL10n.settingsStore = nil
            try? FileManager.default.removeItem(at: url)
        }
        try await body()
    }

    func testCancelledSpotifyQueueRequestShowsNoBannerInGermanAndSpanish() async throws {
        for language in [AppLanguage.german, .spanish] {
            try await withAppLanguage(language) {
                for transportError in CancelledHTTPClient.cancellations(in: language) {
                    let api = SpotifyPlaybackAPI(
                        baseURL: URL(string: "https://api.spotify.com")!,
                        tokenProvider: CancelledTestPlaybackTokenProvider(),
                        httpClient: CancelledHTTPClient(error: transportError)
                    )
                    do {
                        _ = try await api.fetchQueue()
                        XCTFail("Expected the cancelled queue request to throw (\(language))")
                    } catch {
                        XCTAssertNil(
                            QueueViewModel.displayError(for: error, service: .spotify),
                            "A cancelled Spotify queue request showed a banner in \(language): \(error)")
                    }
                }
            }
        }
    }

    func testCancelledSpotifyWebAPIRequestShowsNoBannerInGermanAndSpanish() async throws {
        for language in [AppLanguage.german, .spanish] {
            try await withAppLanguage(language) {
                for transportError in CancelledHTTPClient.cancellations(in: language) {
                    let client = SpotifyAPIClient(
                        tokenProvider: StaticSpotifyAccessTokenProvider(token: "token"),
                        httpClient: CancelledHTTPClient(error: transportError)
                    )
                    do {
                        _ = try await client.currentUserProfile()
                        XCTFail("Expected the cancelled request to throw (\(language))")
                    } catch {
                        XCTAssertNil(
                            QueueViewModel.displayError(for: error, service: .spotify),
                            "A cancelled Spotify request showed a banner in \(language): \(error)")
                    }
                }
            }
        }
    }

    /// The words of a message decide nothing: a real network failure whose sentence happens to
    /// say "cancelled" still shows its banner, and a cancellation never does.
    func testBannerDependsOnTheErrorTypeNotTheMessageWords() async throws {
        try await withAppLanguage(.english) {
            let failure = MusicPlaybackError(
                service: .spotify, reason: .network("The request was cancelled. Try again."), detail: "")
            XCTAssertNotNil(QueueViewModel.displayError(for: failure, service: .spotify))
            XCTAssertNil(QueueViewModel.displayError(for: CancellationError(), service: .appleMusic))
            XCTAssertNil(QueueViewModel.displayError(for: URLError(.cancelled), service: .appleMusic))
        }
    }
}

/// Fails every request the way URLSession does when its task is cancelled.
private final class CancelledHTTPClient: HTTPClient {
    let error: Error

    init(error: Error) {
        self.error = error
    }

    /// The forms a cancelled request reaches the app in, with the Mac's text in `language`.
    static func cancellations(in language: AppLanguage) -> [Error] {
        let text = language == .german ? "abgebrochen" : "cancelado"
        return [
            URLError(.cancelled, userInfo: [NSLocalizedDescriptionKey: text]),
            NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled, userInfo: [NSLocalizedDescriptionKey: text]),
            CancellationError(),
        ]
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        throw error
    }
}

@MainActor
private final class CancelledTestPlaybackTokenProvider: PlaybackAccessTokenProviding {
    func playbackAccessToken() async throws -> String { "token" }
    func refreshedPlaybackAccessToken() async throws -> String { "token" }
}
