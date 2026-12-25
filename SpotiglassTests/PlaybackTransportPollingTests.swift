import XCTest

@testable import Spotiglass

@MainActor
final class PlaybackTransportPollingTests: XCTestCase {
    func testCancelledTransportPollDoesNotSyncImmediately() async {
        let playbackAPI = MockPlaybackAPI()
        let clock = ManualPlaybackClock()
        let viewModel = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: playbackAPI, webCommander: MockWebPlaybackCommander()),
            clock: clock)
        viewModel.isAppActive = true
        viewModel.deviceID = "device-1"
        viewModel.setConnectionState(.ready(deviceID: "device-1"))
        defer { viewModel.transportPollTask?.cancel() }
        let sleeps = await clock.waitForSleepers()
        XCTAssertTrue(sleeps, "the poll waits before its first read")
        let cancelledPoll = viewModel.transportPollTask
        XCTAssertNotNil(cancelledPoll)

        viewModel.restartTransportPollingIfNeeded()
        await cancelledPoll?.value
        let sleepsAgain = await clock.waitForSleepers()

        XCTAssertTrue(sleepsAgain, "the restarted poll waits before its first read")
        XCTAssertFalse(
            playbackAPI.actions.contains("fetchPlayerSnapshot"),
            "Cancelling the transport poll task during sleep must not trigger an immediate GET /v1/me/player."
        )
    }

    func testTransportPollingFailureDoesNotBecomePlaybackError() async {
        let playbackAPI = MockPlaybackAPI()
        playbackAPI.fetchPlayerSnapshotError = SpotifyAPIError.network("offline")
        let viewModel = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: playbackAPI, webCommander: MockWebPlaybackCommander()))
        viewModel.deviceID = "device-1"
        viewModel.setConnectionState(.ready(deviceID: "device-1"))

        await viewModel.syncTransportFromSpotify()

        if case .error = viewModel.connectionState {
            XCTFail("A transport polling failure must not become a playback error.")
        }
    }

    func testPositionOnlyStateChangedDoesNotTriggerTransportFetch() async {
        let playbackAPI = MockPlaybackAPI()
        let viewModel = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: playbackAPI, webCommander: MockWebPlaybackCommander()))
        viewModel.handle(.ready(deviceID: "device-1"))
        await viewModel.syncTransportFromSpotify()
        let track = PlaybackNowPlaying(
            name: "Track",
            artists: ["Artist"],
            albumName: nil,
            albumID: nil,
            albumArtURL: nil,
            durationMilliseconds: 200_000,
            positionMilliseconds: 0,
            uri: "spotify:track:1"
        )
        viewModel.handle(.stateChanged(track, isPaused: false, nextTracks: []))
        let pollLoop = viewModel.transportPollLoopSerial

        for offset in stride(from: 1_000, through: 50_000, by: 1_000) {
            viewModel.handle(
                .stateChanged(
                    track.with(positionMilliseconds: offset),
                    isPaused: false,
                    nextTracks: []
                ))
        }

        XCTAssertEqual(
            viewModel.transportPollLoopSerial,
            pollLoop,
            "SDK position ticks must not restart transport polling."
        )
    }

    func testPlayingPausedOscillationUsesSameTransportPollingKey() {
        let viewModel = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: MockPlaybackAPI(), webCommander: MockWebPlaybackCommander()))
        let track = PlaybackNowPlaying(
            name: "Track",
            artists: ["Artist"],
            albumName: nil,
            albumID: nil,
            albumArtURL: nil,
            durationMilliseconds: 200_000,
            positionMilliseconds: 0,
            uri: "spotify:track:1"
        )
        viewModel.updateStableTransportTrackURI(from: .playing(track))
        XCTAssertEqual(
            viewModel.transportPollingKey(for: .playing(track)),
            viewModel.transportPollingKey(for: .paused(track))
        )
    }

    func testPlayingPausedOscillationDoesNotRestartTransportPoll() async {
        let playbackAPI = MockPlaybackAPI()
        let viewModel = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: playbackAPI, webCommander: MockWebPlaybackCommander()))
        viewModel.isAppActive = true
        defer { viewModel.transportPollTask?.cancel() }
        viewModel.handle(.ready(deviceID: "device-1"))
        await viewModel.syncTransportFromSpotify()
        let track = PlaybackNowPlaying(
            name: "Track",
            artists: ["Artist"],
            albumName: nil,
            albumID: nil,
            albumArtURL: nil,
            durationMilliseconds: 200_000,
            positionMilliseconds: 0,
            uri: "spotify:track:1"
        )
        viewModel.handle(.stateChanged(track, isPaused: false, nextTracks: []))
        viewModel.restartTransportPollingIfNeeded()
        let pollLoop = viewModel.transportPollLoopSerial

        for _ in 0..<40 {
            viewModel.handle(.stateChanged(track, isPaused: true, nextTracks: []))
            viewModel.handle(.stateChanged(track, isPaused: false, nextTracks: []))
        }

        XCTAssertEqual(
            viewModel.transportPollLoopSerial,
            pollLoop,
            "Rapid play/pause SDK ticks must not restart transport polling."
        )
    }

    func testCurrentTransportPollDelayUsesViewModelState() {
        let viewModel = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: MockPlaybackAPI(), webCommander: MockWebPlaybackCommander()))
        let track = PlaybackNowPlaying(
            name: "Track",
            artists: ["Artist"],
            albumName: nil,
            albumID: nil,
            albumArtURL: nil,
            durationMilliseconds: 200_000,
            positionMilliseconds: 0,
            uri: "spotify:track:1"
        )

        viewModel.transportRateLimitedUntil = viewModel.clock.now.advanced(by: .milliseconds(100))
        XCTAssertEqual(viewModel.currentTransportPollDelay(), .seconds(1))

        viewModel.transportRateLimitedUntil = viewModel.clock.now.advanced(by: .seconds(-1))
        XCTAssertEqual(viewModel.currentTransportPollDelay(), .seconds(20))
        XCTAssertNil(viewModel.transportRateLimitedUntil)

        viewModel.localMutationSettleTicksRemaining = 1
        XCTAssertEqual(viewModel.currentTransportPollDelay(), .seconds(1))
        viewModel.localMutationSettleTicksRemaining = 0

        viewModel.beginPendingPlaybackVolumeMutation(target: 0.5)
        XCTAssertEqual(viewModel.currentTransportPollDelay(), .seconds(1))
        viewModel.pendingVolumeMutation = nil

        viewModel.transportTransientErrorCount = 3
        XCTAssertEqual(viewModel.currentTransportPollDelay(), .seconds(8))
        viewModel.transportTransientErrorCount = 0

        XCTAssertEqual(viewModel.currentTransportPollDelay(), .seconds(20))

        viewModel.latestPlayerSnapshot = MusicPlaybackSnapshot(
            transport: MusicPlaybackTransport(shuffle: false, repeatMode: .off),
            activeDevice: nil,
            isPlaying: true
        )
        viewModel.setConnectionState(.playing(track))
        XCTAssertEqual(viewModel.currentTransportPollDelay(), .seconds(2))

        viewModel.latestPlayerSnapshot = MusicPlaybackSnapshot(
            transport: MusicPlaybackTransport(shuffle: false, repeatMode: .off),
            activeDevice: nil,
            isPlaying: false
        )
        viewModel.setConnectionState(.paused(track))
        XCTAssertEqual(viewModel.currentTransportPollDelay(), .seconds(8))

        viewModel.setConnectionState(.ready(deviceID: "device-1"))
        XCTAssertEqual(viewModel.currentTransportPollDelay(), .seconds(20))

        viewModel.setConnectionState(.disconnected)
        XCTAssertEqual(viewModel.currentTransportPollDelay(), .seconds(30))
    }

    func testResolvedTransportTrackURIFallsBackToStableURI() {
        let viewModel = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: MockPlaybackAPI(), webCommander: MockWebPlaybackCommander()))
        viewModel.stableTransportTrackURI = "spotify:track:stable"
        XCTAssertEqual(viewModel.resolvedTransportTrackURI("spotify:track:live"), "spotify:track:live")
        XCTAssertEqual(viewModel.resolvedTransportTrackURI(nil), "spotify:track:stable")
        XCTAssertEqual(viewModel.resolvedTransportTrackURI(""), "spotify:track:stable")
    }

    func testShouldRunTransportPollingRequiresDeviceAndActiveApp() {
        let viewModel = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: MockPlaybackAPI(), webCommander: MockWebPlaybackCommander()))
        viewModel.isAppActive = true
        XCTAssertFalse(viewModel.shouldRunTransportPolling(for: .ready(deviceID: "d")))
        viewModel.handle(.ready(deviceID: "device-1"))
        XCTAssertTrue(viewModel.shouldRunTransportPolling())
        viewModel.isAppActive = false
        XCTAssertFalse(viewModel.shouldRunTransportPolling())
    }

    func testScopeDeniedSnapshotFetchSurfacesReconnectablePlaybackError() async {
        let playbackAPI = MockPlaybackAPI()
        playbackAPI.fetchPlayerSnapshotError = SpotifyAPIError.insufficientScope(
            requiredScopes: ["user-read-playback-state"],
            message: nil,
            details: "Scope preflight denied GET /v1/me/player"
        )
        let viewModel = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: playbackAPI, webCommander: MockWebPlaybackCommander()))
        viewModel.deviceID = "local-device"
        viewModel.setConnectionState(.ready(deviceID: "local-device"))

        await viewModel.syncTransportFromSpotify()

        guard case .error(let error) = viewModel.connectionState else {
            return XCTFail("A missing playback scope must surface an actionable transport error")
        }
        XCTAssertEqual(error.action, .reauthenticate)
        XCTAssertEqual(error.message, SpotiglassL10n.string("error.spotify.insufficientPermissions"))
        XCTAssertNil(viewModel.currentNowPlaying)
        XCTAssertFalse(viewModel.isPlaybackTransportReady)
    }

    /// Music playing on another Connect device, then the player read gets a 401 the API's one
    /// token refresh couldn't fix: the bar kept the old song as playing and read again every
    /// 2 s (#598). It now says "sign in again" and stops reading.
    func testA401OnThePlayerReadSaysSignInAgainAndStopsReading() async {
        let playbackAPI = MockPlaybackAPI()
        playbackAPI.snapshotResponses = [
            MusicPlaybackSnapshot(
                transport: MusicPlaybackTransport(shuffle: false, repeatMode: .off),
                activeDevice: MusicPlaybackDevice(
                    deviceID: "phone-device", isActive: true, isRestricted: false, name: "Phone", type: "smartphone"),
                isPlaying: true,
                item: .track(
                    PlaylistBrowsingTestFixtures.fallbackTrack(id: "remote", name: "Remote song", artistId: "a")),
                progressMilliseconds: 42_000
            )
        ]
        let viewModel = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: playbackAPI, webCommander: MockWebPlaybackCommander()))
        viewModel.deviceID = "local-device"
        viewModel.setConnectionState(.ready(deviceID: "local-device"))
        await viewModel.syncTransportFromSpotify()
        guard case .playing = viewModel.connectionState else {
            return XCTFail("Expected the remote song playing, got \(viewModel.connectionState)")
        }
        XCTAssertEqual(viewModel.currentTransportPollDelay(), .seconds(2))

        playbackAPI.fetchPlayerSnapshotError = SpotifyAPIError.unauthorized
        await viewModel.syncTransportFromSpotify()

        guard case .error(let error) = viewModel.connectionState else {
            return XCTFail("The 401 left the bar on \(viewModel.connectionState)")
        }
        XCTAssertEqual(error.action, .reauthenticate)
        XCTAssertEqual(error.title, SpotiglassL10n.string("error.playback.signInAgain.title"))
        XCTAssertFalse(viewModel.shouldRunTransportPolling(), "the player is still read after the 401")
    }

    func testRemoteSnapshotDrivesPlayingTransportWithInterpolatedProgress() async {
        let playbackAPI = MockPlaybackAPI()
        let remoteDevice = MusicPlaybackDevice(
            deviceID: "phone-device",
            isActive: true,
            isRestricted: false,
            name: "Phone",
            type: "smartphone"
        )
        let remoteTrack = MusicTrack(
            id: "remote-track",
            name: "Remote song",
            artists: ["Remote artist"],
            albumArtworkURL: URL(string: "https://example.com/remote.png"),
            albumName: "Remote album",
            albumID: "remote-album",
            durationMilliseconds: 180_000,
            isExplicit: false,
            isPlayable: true,
            linkedFromID: nil,
            uri: "spotify:track:remote-track"
        )
        playbackAPI.snapshotResponses = [
            MusicPlaybackSnapshot(
                transport: MusicPlaybackTransport(shuffle: false, repeatMode: .off),
                activeDevice: remoteDevice,
                isPlaying: true,
                item: .track(remoteTrack),
                progressMilliseconds: 42_000
            )
        ]
        let viewModel = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: playbackAPI, webCommander: MockWebPlaybackCommander()))
        viewModel.deviceID = "local-device"
        viewModel.setConnectionState(.ready(deviceID: "local-device"))

        await viewModel.syncTransportFromSpotify()

        guard case .playing(let nowPlaying) = viewModel.connectionState else {
            return XCTFail("Expected remote playback to publish a playing transport state")
        }
        XCTAssertEqual(nowPlaying.name, "Remote song")
        XCTAssertEqual(nowPlaying.artistText, "Remote artist")
        XCTAssertEqual(nowPlaying.albumArtURL?.absoluteString, "https://example.com/remote.png")
        XCTAssertEqual(nowPlaying.positionMilliseconds, 42_000)
        XCTAssertEqual(viewModel.activePlaybackDeviceID, "phone-device")
        XCTAssertTrue(viewModel.isRemotePlaybackActive)
        XCTAssertTrue(viewModel.progressAnchor?.isAdvancing == true)
        XCTAssertEqual(viewModel.progressAnchor?.positionMilliseconds, 42_000)

        viewModel.handle(
            .stateChanged(
                PlaybackNowPlaying(
                    name: "Idle SDK track",
                    artists: ["Local artist"],
                    albumName: nil,
                    albumID: nil,
                    albumArtURL: nil,
                    durationMilliseconds: 90_000,
                    positionMilliseconds: 0,
                    uri: "spotify:track:local"
                ),
                isPaused: true,
                nextTracks: []
            ))
        XCTAssertEqual(viewModel.currentNowPlaying?.uri, "spotify:track:remote-track")
    }

    func testLocalSDKStateRemainsAuthoritativeWhenSnapshotContainsItem() async {
        let playbackAPI = MockPlaybackAPI()
        let localDevice = MusicPlaybackDevice(
            deviceID: "local-device",
            isActive: true,
            isRestricted: false,
            name: "Wax",
            type: "computer"
        )
        let snapshotTrack = PlaylistBrowsingTestFixtures.fallbackTrack(
            id: "snapshot-track",
            name: "Snapshot track",
            artistId: "snapshot-artist"
        )
        playbackAPI.snapshotResponses = [
            MusicPlaybackSnapshot(
                transport: MusicPlaybackTransport(shuffle: false, repeatMode: .off),
                activeDevice: localDevice,
                isPlaying: true,
                item: .track(snapshotTrack),
                progressMilliseconds: 25_000
            )
        ]
        let viewModel = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: playbackAPI, webCommander: MockWebPlaybackCommander()))
        viewModel.deviceID = "local-device"
        let sdkTrack = PlaybackNowPlaying(
            name: "SDK track",
            artists: ["SDK artist"],
            albumName: nil,
            albumID: nil,
            albumArtURL: nil,
            durationMilliseconds: 100_000,
            positionMilliseconds: 7_000,
            uri: "spotify:track:sdk-track"
        )
        viewModel.setConnectionState(.playing(sdkTrack))

        await viewModel.syncTransportFromSpotify()

        XCTAssertEqual(viewModel.currentNowPlaying?.uri, "spotify:track:sdk-track")
        XCTAssertEqual(viewModel.currentNowPlaying?.positionMilliseconds, 7_000)
        XCTAssertFalse(viewModel.isRemotePlaybackActive)
    }

    func testRemoteSnapshotDrivesPausedEpisodeTransportState() async {
        let playbackAPI = MockPlaybackAPI()
        let remoteDevice = MusicPlaybackDevice(
            deviceID: "phone-device",
            isActive: true,
            isRestricted: false,
            name: "Phone",
            type: "smartphone"
        )
        let episode = MusicEpisode(
            id: "episode-1",
            name: "Remote episode",
            showName: "Remote show",
            artworkURL: URL(string: "https://example.com/show.png"),
            durationMilliseconds: 600_000,
            isPlayable: true,
            uri: "spotify:episode:episode-1"
        )
        playbackAPI.snapshotResponses = [
            MusicPlaybackSnapshot(
                transport: MusicPlaybackTransport(shuffle: false, repeatMode: .off),
                activeDevice: remoteDevice,
                isPlaying: false,
                item: .episode(episode),
                progressMilliseconds: 12_000
            )
        ]
        let viewModel = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: playbackAPI, webCommander: MockWebPlaybackCommander()))
        viewModel.deviceID = "local-device"
        viewModel.setConnectionState(.ready(deviceID: "local-device"))

        await viewModel.syncTransportFromSpotify()

        guard case .paused(let nowPlaying) = viewModel.connectionState else {
            return XCTFail("Expected remote episode playback to publish a paused transport state")
        }
        XCTAssertEqual(nowPlaying?.name, "Remote episode")
        XCTAssertEqual(nowPlaying?.artistText, "Remote show")
        XCTAssertEqual(nowPlaying?.positionMilliseconds, 12_000)
        XCTAssertFalse(viewModel.progressAnchor?.isAdvancing == true)
    }

    func testRemotePlayPauseCommandsTargetActiveConnectDevice() async {
        let playbackAPI = MockPlaybackAPI()
        let remoteDevice = MusicPlaybackDevice(
            deviceID: "phone-device",
            isActive: true,
            isRestricted: false,
            name: "Phone",
            type: "smartphone"
        )
        let track = PlaylistBrowsingTestFixtures.fallbackTrack(
            id: "remote-track",
            name: "Remote song",
            artistId: "remote-artist"
        )
        playbackAPI.snapshotResponses = [
            MusicPlaybackSnapshot(
                transport: MusicPlaybackTransport(shuffle: false, repeatMode: .off),
                activeDevice: remoteDevice,
                isPlaying: true,
                item: .track(track),
                progressMilliseconds: 1_000
            )
        ]
        let viewModel = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: playbackAPI, webCommander: MockWebPlaybackCommander()))
        viewModel.deviceID = "local-device"
        viewModel.setConnectionState(.ready(deviceID: "local-device"))
        await viewModel.syncTransportFromSpotify()

        XCTAssertTrue(viewModel.isPlaybackToggleReady)
        await viewModel.togglePlayPause()
        await viewModel.togglePlayPause()

        XCTAssertEqual(
            playbackAPI.actions.filter { $0 == "pause:phone-device" || $0 == "resume:phone-device" },
            ["pause:phone-device", "resume:phone-device"]
        )
    }

    func testTransportPollingKeyIgnoresPosition() {
        let viewModel = PlaybackSessionViewModel(
            provider: SpotifyPlaybackProvider(playbackAPI: MockPlaybackAPI(), webCommander: MockWebPlaybackCommander()))
        let track = PlaybackNowPlaying(
            name: "Track",
            artists: ["Artist"],
            albumName: nil,
            albumID: nil,
            albumArtURL: nil,
            durationMilliseconds: 200_000,
            positionMilliseconds: 0,
            uri: "spotify:track:1"
        )
        let playing = PlaybackConnectionState.playing(track)
        let playingAdvanced = PlaybackConnectionState.playing(track.with(positionMilliseconds: 42_000))
        XCTAssertEqual(
            viewModel.transportPollingKey(for: playing),
            viewModel.transportPollingKey(for: playingAdvanced)
        )
        XCTAssertNotEqual(playing, playingAdvanced)
    }
}
